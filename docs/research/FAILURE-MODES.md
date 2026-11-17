# Failure modes Fabric must not have

This catalog comes from the complete public history of Element's Matrix
clients, SDKs and servers. It records what goes wrong and why. It does not
prescribe solutions: every Fabric mechanism is designed from the ground up
(see "How research on other clients is used" in `docs/REQUIREMENTS.md`).
Element's fixes appear only as evidence of what was tried and whether it held.

## Scope and numbers

- 21 repositories, 145,253 issues and pull requests, back to the first item
  in each (element-web 2015, matrix-ios-sdk 2014): element-web,
  element-desktop, element-x-ios, element-x-android, element-ios,
  element-android, riot-android, element-meta, element-call, hydrogen-web,
  synapse, matrix-authentication-service, sygnal, sydent, matrix-rust-sdk,
  matrix-js-sdk, matrix-react-sdk, matrix-ios-sdk, sliding-sync, vodozemac,
  matrix-rust-components-swift.
- 76,410 items left after removing feature requests, tasks, bots, releases
  and translation noise (every defect report plus every fix-like PR).
- 26 failure domains, each pre-digested by script (counts per repo and per
  year, highest-signal items) and then researched by one of five agents that
  walked the history year by year, read the bug reports and traced each
  failure to the change that fixed it.
- Result: 333 distinct failure modes, 106 critical, 262 architectural
  (cannot be fixed later without restructuring the data model, concurrency
  model, persistence and ordering, process model, crypto state machine, sync
  model or rendering pipeline).
- Per-domain detail, with evidence links for every mode, lives in
  `docs/research/failure-modes/<domain>.md`. This file is the index and the
  synthesis.

## The headline

The same failures recur across every client generation from 2015 to 2026:
riot-android to RiotX to Element X Android, Element iOS to Element X iOS,
matrix-js-sdk to the Rust SDK. Rewrites reintroduced them because the cause
was architectural, not the code. "Clear cache and reload" appears as the fix
in 229 issues across every repository and every year: the clients' local
state could drift from the truth, and the only repair was to throw it away.

The failures cluster into a small number of root causes. Fabric's
architecture has to make each of these impossible by construction. Patching
symptoms is what Element did for a decade, and it did not converge.

## Root causes and the laws Fabric must obey

Each law below names a root cause that produced many of the 333 failure
modes, with representative evidence, and the property Fabric's design must
guarantee. How Fabric guarantees it is the architecture's job; the law only
states what must hold.

### 1. Acknowledge only what is durably processed

Sync positions and to-device positions were persisted separately from, or
before, the data they acknowledge, and more than one consumer acknowledged
the same device stream. Room keys and events were lost permanently; to-device
messages are deleted server-side once acknowledged. This recurs in every
generation (element-meta#762, element-web#23113, element-web#24682).

Law: the effects of a sync response and the position that acknowledges it
commit together or not at all. Exactly one consumer acknowledges the device's
streams.

### 2. Exactly one writer, fenced, with no wall-clock leases

Tabs, iOS notification extensions, share extensions and background
processes wrote the same crypto store and sync token. Lease locks were
outlived by suspended processes, and per-process caches went stale after
another process wrote. The results were wedged Olm sessions, Megolm index
reuse, one-time key loss, duplicate notifications and contradictory badges
across three SDK generations (element-web#2325, element-ios#7618,
matrix-rust-sdk#3313, matrix-rust-sdk#6404, element-web#28168).

Law: one process owns sync and crypto at a time. Ownership is released by the
operating system when the owner dies, every write is fenced by an ownership
generation checked inside the write transaction, timing never relies on wall
clocks, and no crypto state is cached across transactions. This applies
directly to Fabric's app and background agent.

### 3. Multi-step and must-succeed work is durable, idempotent and resumable

Encrypt-then-send, key distribution, one-time key generate-then-upload,
identity reset, backup reset, secret-storage key rotation, refresh-token
rotation, DM creation and logout were in-memory promise chains, often doing
the destructive step first, with no journal. Any crash, kill, refresh or
interrupted authentication left permanently inconsistent state. Must-succeed
requests (to-device key shares, signature uploads, claims) were
fire-and-forget or retried with new transaction IDs (element-web#12851,
element-web#13338, element-web#34642, element-web#34866, matrix-rust-sdk#1415).

Law: every multi-step or must-succeed operation is a persisted intent with a
stable idempotency key, commits before it acts, resumes after a crash, retries
under one central policy, and verifies its outcome.

### 4. Derived state is a projection of the store, never a side effect

Notifications, unread counts, badges, room-list order, previews, shields,
UTD status, aggregations (edits, reactions, threads) and call rings were
produced by event listeners, UI callbacks or transient triggers. Lost
triggers lost notifications, replays re-notified, nothing withdrew stale
ones, and late inputs (a room key arriving after the message) never updated
what had already been computed (matrix-rust-sdk#5746, react-sdk#9494,
element-x-android#6793, element-x-android#5521).

Law: every derived value is a pure function of persisted inputs, recomputed in
the same transaction as any input change, with one change feed. Notification
delivery is itself a projection with a durable delivered and withdrawn ledger.

### 5. One persisted order per room, with explicit gaps

Timelines were in-memory lists cleared on limited syncs, ordered by
origin_server_ts or arrival time or per-page sorting, and when a gap model
finally existed (Rust linked chunks, 2025) a higher layer flattened it away.
Users saw missing blocks, mangled order, receipts on the wrong event and
unread state that flipped across restarts. Mentions inside gaps were never
evaluated, so notifications were missed after any offline period.

Law: each room has one persisted, server-derived order. Unknown ranges are
first-class persisted gaps. Completeness is never inferred, and anything that
depends on completeness (notifications, counts, search) knows about gaps.

### 6. Replace state from authoritative snapshots and repair per room

Local state was a mutated cache of server state, built by replaying events in
arrival order, with lazy-loaded membership assumed complete. Membership, power
levels, names, encryption flags, spaces and room lists drifted with no repair
path except clearing the cache.

Law: room state is replaced from authoritative snapshots, completeness is
tracked explicitly, any loss of continuity marks dependent data (device lists,
membership) as needing revalidation, and drift is repaired automatically per
room.

### 7. Decide on whole batches, not single events

Events were processed one by one in arrival order. A message already read on
another device while the Mac slept still notified, hangups arrived after the
ring had fired, and reconnects replayed floods.

Law: a sync batch is reduced as a unit (receipts, redactions, hangups and
reads applied) before deciding what to notify, ring or count.

### 8. Make uncertainty explicit in types; never recover destructively

Unknown encryption was treated as unencrypted (plaintext leaks). An
unreadable keychain was treated as no session (logout and a new device). A
missing one-time key count was treated as zero (upload storms). A loading
identity was treated as unverified (forced resets). Local bugs showed as
"offline" and offline showed as "logged out". Clients then wiped crypto
stores, tokens or caches on errors, turning recoverable faults into permanent
history loss (element-ios#5567, element-web#33986, element-desktop#1816,
element-web#31607, matrix-ios-sdk#1485).

Law: unknown, unavailable and absent are distinct cases in the type system at
every boundary. Every failure is classified into a typed error with a fixed
policy. Nothing destructive happens automatically.

### 9. Parse leniently, losslessly and in isolation; follow the spec, not Synapse

One unknown enum value, malformed m.direct entry, string power level or
invalid user ID aborted a room, the whole room list or the whole sync.
Signatures were checked over re-encoded objects that had dropped unknown
fields. Clients depended on Synapse behaviours that the spec does not require,
and broke on Conduit-family servers, the same family as Fabric's tuwunel test
server (matrix-rust-sdk#5883, element-x-ios#3489, matrix-rust-sdk#3211,
element-web#22565, element-web#27285).

Law: decode per item, keep unknown values and fields, verify signatures over
the original bytes, isolate faults to the smallest unit (event, then room),
and implement the spec rather than one server's behaviour.

### 10. Identity, store and credentials live and die together

Credentials and device IDs survived while crypto stores were evicted, purged
from caches, lost on full disks, rolled back by backup restore or copied to a
new machine. The result was new identity keys under old device IDs, or ratchet
rollback (element-x-ios#389, element-ios#2361, element-web#3822).

Law: credentials, device identity and crypto store form one unit with
rollback and copy detection, stored where the OS will not evict it.

### 11. Cost scales with the change and the visible, never with the account

Whole-account in-memory models with whole-snapshot persistence made startup,
saves, memory and catch-up cost O(account). History was re-decrypted at every
launch, all voice messages were decoded for waveforms, resets rewrote every
row, and per-item boundary crossings (FFI calls, store lookups) ran per row
(element-web#3252, matrix-js-sdk#4961, element-web#13266, matrix-rust-sdk#1979).

Law: persistence is incremental, rendering is proportional to what is
visible, resets are O(1), bulk work is chunked under a time budget, caches
are bounded, and there are no per-row hops across actor or process
boundaries.

### 12. The main thread only draws

Crypto ran on keydown, store reads per cell, decryption and notification
posting on the main thread, and launch blocked on network requests to
/versions, OIDC metadata or vendor config, which hung offline launches and
caused forced logouts (element-web#21612, element-ios#4307, element-web#32396).

Law: the main thread does UI only. Launch does no blocking network I/O and
shows cached state immediately.

### 13. One request coordinator for everything

Retry and rate-limit policy lived at each call site. Must-succeed work was
never retried, while never-succeed work looped at 100% CPU: /keys/query
loops, /event and /relations storms, 40,000 key requests, thumbnails retried
every two seconds, offline pagination loops from 2015 to 2025. Timeouts
measured total duration instead of progress, so large uploads, downloads and
initial syncs were killed mid-transfer and restarted from zero.

Law: one coordinator owns all requests with single-flight deduplication,
negative caching, backoff with jitter, connectivity gating, global 429
handling, progress-based timeouts and resumable transfers.

### 14. Monotonic time for timers, server time for freshness

Wall-clock time drove leases, retry timers and call lifetimes. A wound-back
clock hung startup, a retry timer waited 76 million ms across sleep, and calls
rang forever under clock skew (element-web#28168, element-web#544).

Law: liveness, timers and leases use monotonic time. Event freshness uses
server-provided age. Sleep and clock changes are expected inputs.

### 15. Supervise every loop and surface every failure

Background workers latched into failure, sync threads paused, push
registration died silently, and settings were disabled without telling the
user. Security operations swallowed errors behind unbounded spinners.

Law: every long-running loop is supervised and reports liveness. Every user
or security operation ends in a typed outcome the UI renders. "Notifications
are paused" is a visible state, never a silent one.

### 16. Shared server documents are edited against the latest copy

Whole-document read-modify-write of m.direct, push rules, power levels and
space children from stale reads wiped data for every device
(matrix-rust-sdk#3410). Clients assumed read-after-write from the server.

Law: edits to shared documents start from the latest server copy, detect
conflicts, and never write back stale state. Fabric applies its own membership
changes locally rather than waiting for the server to echo them.

### 17. Do not trust server-computed counts or push decisions

The server cannot evaluate push rules or count mentions in encrypted rooms,
its counting has had bugs for a decade, and non-Synapse servers ship
divergent default rules.

Law: notification decisions and unread counts are computed by Fabric over
decrypted content and the user's rules.

### 18. Use the platform; one code path per concern

Custom editors broke IMEs, dead keys, autocorrect and spell check.
Custom-drawn UI was invisible to screen readers. Keyring wrappers mishandled
OS errors. Media URLs, rendering surfaces (timeline, notification, preview),
encryption decisions and focus handling each had several independent code
paths that drifted apart (58 composer focus bugs).

Law: use the native subsystem whenever one exists (text input, accessibility,
Keychain), and have exactly one implementation of each concern.

### 19. Serialize per room, cancel stale work

Sync handling, pagination, resets, local echo insertion and room switching
mutated shared timeline state concurrently, and stale in-flight results were
applied after resets.

Law: changes to a room are serialized, and results from superseded work are
discarded rather than applied.

### 20. Every resource has an owner

Listeners, native handles, tasks and retain cycles were never released, so
apps slowed and bloated over days and background extensions were killed,
missing notifications (element-x-ios#1243, element-x-ios#1923).

Law: every task, observer and handle is owned and cancelled with its owner.
The always-on agent's memory and CPU stay flat over weeks.

### 21. Coalesce ephemeral and bulk data

Presence, receipts, typing and membership floods went through per-event
pipelines and re-rendered on every change.

Law: ephemeral and bulk updates are coalesced before they reach storage and
UI.

### 22. Budgets are enforced by tests

Performance regressions were found by users every year (launch went from
200 ms to 4 s in one release), and idle CPU was never measured, so decorative
animations regressed seven times.

Law: latency, memory and idle-CPU budgets are checked automatically and
regressions fail the build.

### 23. Observability without leaking secrets

There were no correlation IDs on to-device messages, no record of which
devices received which session, no UTD reason taxonomy, and logs sometimes
contained plaintext or tokens.

Law: every crypto and sync hop logs correlation identifiers and typed reasons
through `os.Logger`, and secrets live in types that cannot be logged.

### 24. Strings and locales are safe by default

User text was re-scanned by template engines, broken translated placeholders
crashed notification construction, and locale-sensitive case mapping broke
login on Turkish systems.

Law: protocol strings use locale-independent operations, and user-facing
strings are checked at compile time.

## Critical failure modes

All 106 failure modes the researchers rated critical, grouped by domain in priority order (missed notifications first, the owner's biggest pain), most frequent first within a domain. Full detail for each is in the linked domain report.

### notifications-missed-delayed-wrong

Domain report: [failure-modes/notifications-missed-delayed-wrong.md](failure-modes/notifications-missed-delayed-wrong.md) (2643 matching complaints).

#### C1. Notifications driven by transient triggers instead of derived from synced state

ARCHITECTURAL. Affected: riot-android 2016-2019, element-android 2019-2023, element-ios 2019-2024, element-x-ios/android 2023-2026, Sygnal and Synapse pushers. Roughly 180 related items.

- **Symptom.** Messages arrive with no notification or only some notified (10 messages, 2 notifications); nothing for messages that arrived while the device was off or asleep
- **Root cause.** Each external trigger (FCM/APNs/UnifiedPush message, WorkManager job, NSE run) is the unit of work: fetch one event, show one notification. Lost, coalesced or delayed triggers, or a process dying mid-handling, lose the notification for good because nothing re-derives what should be shown. APNs delivers only one notification after offline periods; Sygnal 429s and queue backlogs drop pushes; Synapse pusher stalls/ignores backoff; Android caps posted notifications; Android 15 starts handlers without network
- **Triggers.** Sleep/power off, network flapping, process killed mid-handling, push provider outage or rate limit, bursts, OS notification caps
- **What was tried.** Patches each generation (foreground service, WorkManager retries, NSE trimming); element-x-ios#5055 (2026) finally proposes computing notification IDs locally and delivering undelivered ones. Ten years of recurrence 2016-2026 across riot-android, element-android, element-ios, both Element X apps
- **Fabric invariant.** Visible notifications are a pure function of the persisted store (live events after a notification baseline, receipts, push rules, decryption results, durable delivered-ledger keyed by event ID); the sync owner recomputes the pending set after every committed batch and at startup; wake-ups only trigger recomputation
- **Regression test.** [fault injection] nio sends 20 messages in 4 rooms; kill -9 agent after batch commit but before posts; restart; sink records exactly 20 posts. Kill before commit; restart; 20 posts none twice. Block network 10 min, send 20, restore; all accounted for under catch-up policy
- **Evidence.** [element-hq/riot-android#2266](https://github.com/element-hq/riot-android/issues/2266), [element-hq/riot-android#2800](https://github.com/element-hq/riot-android/issues/2800), [element-hq/element-x-ios#1923](https://github.com/element-hq/element-x-ios/issues/1923), [element-hq/element-x-ios#5055](https://github.com/element-hq/element-x-ios/issues/5055)

#### C2. Background sync stops or latches with no recovery and no user signal

ARCHITECTURAL. Affected: riot-android 2017-2019, element-android 2022, element-web 2017-2023, element-x-ios 2023, element-x-android 2025-2026. Roughly 60 related items.

- **Symptom.** Notifications stop for hours/days until app opened, cache cleared or reboot, while UI claims 'Listening for events'
- **Root cause.** Ad hoc sync supervision: element-android SyncWorker merged prior failure result into next run input so one exception disabled syncing until cache clear; SyncThread stuck in PAUSE; web not reconnecting after wake; one invalid event failing a whole notification batch; silent APNs registration death; secondary accounts not syncing
- **Triggers.** Uncaught exception in background job, persisted failure state, sleep/wake, network change, malformed event, multi-account
- **What was tried.** Per-incident local fixes; no client has a watchdog surfacing 'notifications paused' Recurs every couple of years in each client
- **Fabric invariant.** Sync ownership is an explicit state machine with total transitions; every error retries with bounded backoff; no failure state persists across restarts; per-event failure isolation; watchdog requires a successful sync within 2x long-poll timeout else posts a single 'notifications paused' notice withdrawn on recovery
- **Regression test.** [fault injection] Proxy returns 500/resets/30s stalls for 10 min while nio sends 5 messages; restore; agent recovers within backoff cap, 5 notified, paused notice posted once and withdrawn. Inject malformed event in batch with 3 good ones; 3 posts and a logged error
- **Evidence.** [element-hq/element-android#6837](https://github.com/element-hq/element-android/pull/6837), [element-hq/element-android#6782](https://github.com/element-hq/element-android/issues/6782), [element-hq/element-android#6884](https://github.com/element-hq/element-android/pull/6884), [element-hq/element-web#23026](https://github.com/element-hq/element-web/issues/23026)

#### C3. Two processes share sync and crypto: stale caches, wedged Olm sessions, lost to-device, refresh-token races

ARCHITECTURAL. Affected: element-ios 2023-2024, element-x-ios 2023-2026, element-x-android 2024, matrix-rust-sdk 2023-2026, MAS. Roughly 40 related items.

- **Symptom.** UTDs in notifications and app, wedged Olm sessions, messages others cannot decrypt, spurious hard logouts that silently end notifications
- **Root cause.** App and NSE share a store; in-memory Olm session caches went stale when the other process advanced ratchets; NSE answered key requests and encrypted; share extension reused indexes; two sync loops raced for once-delivered to-device events; rotating OAuth refresh tokens refreshed concurrently or while one process was suspended mid-refresh gave invalid_grant
- **Triggers.** Handover with to-device in flight, process suspended holding state, background key requests, token expiry near handover
- **What was tried.** Cross-process lock and cache clear on lock acquisition (rust-sdk#3338/#3343), refresh lock (rust-sdk#2440), MAS idempotent refresh; logout race reopened 2026 (rust-sdk#6794) Same class reappears in each multi-process feature (NSE, share extension)
- **Fabric invariant.** One lease holder with a monotonically increasing fencing token checked inside every write transaction (crypto store, sync token, ledger, credentials); acquiring the lease drops all in-memory crypto/session/push-rule/credential caches; non-owner never sends to-device, encrypts, answers key requests or refreshes tokens; refreshed tokens committed before old discarded; invalid_grant re-reads store before logout
- **Regression test.** [fault injection] App and agent concurrently, forced handover every 3 s for 5 min while nio+vodozemac peer sends Olm to-device, Megolm and key requests: zero UTD, no new Olm session from missing OTK or bad MAC, each message posted once. SIGSTOP owner mid-refresh, lease expires, other refreshes, SIGCONT: fenced commit fails, reload, still logged in
- **Evidence.** [matrix-org/matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110), [matrix-org/matrix-rust-sdk#3338](https://github.com/matrix-org/matrix-rust-sdk/pull/3338), [matrix-org/matrix-rust-sdk#3343](https://github.com/matrix-org/matrix-rust-sdk/pull/3343), [matrix-org/matrix-rust-sdk#1928](https://github.com/matrix-org/matrix-rust-sdk/issues/1928)

#### C4. Encrypted rooms: push decisions made by a server that cannot read the event; incomplete local push context

ARCHITECTURAL. Affected: element-web 2016-2022, element-x-ios and element-x-android 2023-2026. Roughly 35 related items.

- **Symptom.** Mentions/keywords in E2EE group rooms never notify with mentions-only settings, or every encrypted message notifies; encrypted-group settings do nothing
- **Root cause.** Server evaluates rules on m.room.encrypted so it pushes all or none; needed MSC4028; client evaluation lacked context (m.room.create missing so power levels unknown, @room and call rules filtered out; rooms SS never saw)
- **Triggers.** Encrypted group rooms with non-default settings, keywords, @room, unloaded rooms
- **What was tried.** MSC4028 server change, SDK required-state fixes (rust-sdk#5486); UI warnings 'homeserver does not support this' 2016 web, 2023-2026 Element X
- **Fabric invariant.** Every event in an encrypted room is evaluated locally on decrypted cleartext with member count, own name, sender and room power levels and room version from the store; server push decisions and unread_notifications never used for E2EE rooms; missing context is fetched before evaluating
- **Regression test.** Element-style mentions-only (disable notify on .m.rule.message and .m.rule.encrypted); in encrypted room nio moderator and member send plain, intentional mention, keyword, moderator @room, member @room; posts only for mention, keyword, moderator @room; with tuwunel defaults and spec defaults
- **Evidence.** [element-hq/element-x-android#775](https://github.com/element-hq/element-x-android/issues/775), [element-hq/element-x-ios#2411](https://github.com/element-hq/element-x-ios/issues/2411), [element-hq/element-x-ios#3811](https://github.com/element-hq/element-x-ios/issues/3811), [element-hq/element-x-android#7557](https://github.com/element-hq/element-x-android/issues/7557)

#### C5. Read receipts sent when the user did not actually see the message

ARCHITECTURAL. Affected: element-web 2015-2026, element-ios 2021, element-android 2022. Roughly 25 related items.

- **Symptom.** Notifications pop and vanish on all devices; sender sees 'read'; idle laptop with room open marks messages read so phone never alerts
- **Root cause.** Receipts fired by view-layer visibility callbacks or mouse movement; element-android kept the timeline adapter attached while paused so background events were 'seen' (fixed by detaching on pause, #7734); web sent receipts on idle foreground windows, cursor over window, any open room, mouse over hidden Electron window
- **Triggers.** Last-open room left open, window behind another app, screen locked, idle user, app backgrounded
- **What was tried.** Repeated local fixes; regression in 2022 introduced by threaded receipt work 2015, 2019, 2021, 2022, still open for Electron
- **Fabric invariant.** Receipts/fully_read sent only when main window key and on screen, session unlocked, user input within N s, and the row at least 50% visible for 1 s; the agent never originates receipts
- **Regression test.** Room open, another window key; nio sends; no /receipt or /read_markers for 60 s and a post recorded; make window key and scroll; one receipt. Repeat locked and idle
- **Evidence.** [element-hq/element-android#7643](https://github.com/element-hq/element-android/issues/7643), [element-hq/element-android#7734](https://github.com/element-hq/element-android/pull/7734), [element-hq/element-web#408](https://github.com/element-hq/element-web/issues/408), [element-hq/element-web#427](https://github.com/element-hq/element-web/issues/427)

### e2ee-multi-process-and-store-integrity

Domain report: [failure-modes/e2ee-multi-process-and-store-integrity.md](failure-modes/e2ee-multi-process-and-store-integrity.md) (282 matching complaints).

#### C6. Store-encryption key in the OS keychain lost, locked or overwritten

ARCHITECTURAL. Affected: Element Desktop (keytar, then safeStorage) 2020-2026; relevant to Fabric's per-account Keychain item under ad-hoc signing. Roughly 40 related items.

- **Symptom.** 'Unable to restore session' with bad MAC or no pickle key found, boot loops, refusal to start without 'weaker encryption', keys unusable after keyring unlock, Desktop and Nightly overwriting each other.
- **Root cause.** Pickle key lost for unknown reasons (element-desktop#1816, element-web#32521); wrong key loops (element-web#16343); locked keyring read as absent, so the app used a default key and overwrote the still-valid secret, turning a transient hiccup (lock, ACL invalidated by re-sign/update) into permanent loss (element-web#33986); no retry after unlock (#32279); channels/profiles not namespaced (#15432, #14287); half-finished logout destroyed the key first (#35064).
- **Triggers.** Keychain locked at launch, app re-signing/updates, multiple channels, interrupted logouts.
- **What was tried.** Overwrite protection only in 2026. 2020-2026.
- **Fabric invariant.** Keychain reads return present(key), absent or unavailable(OSStatus); only confirmed absent plus absent store means no session; unavailable never overwrites, deletes or recreates the item or wipes the store (locked state, retry on unlock/user action, same in app and agent); items namespaced by account and channel, ThisDeviceOnly and non-synchronisable, deleted only on explicit logout.
- **Regression test.** SecretStore mocked to return unavailable at launch: locked state shown, no Keychain writes, store untouched; switch to present: session resumes without loss; documented manual check that a rebuilt ad-hoc signature leads to resumption, not a new session.
- **Evidence.** [element-hq/element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), [element-hq/element-web#32521](https://github.com/element-hq/element-web/issues/32521), [element-hq/element-desktop#1077](https://github.com/element-hq/element-desktop/issues/1077), [element-hq/element-web#16343](https://github.com/element-hq/element-web/issues/16343)

#### C7. Schema migrations corrupt or brick the store

ARCHITECTURAL. Affected: Element Web/Desktop Rust migration 2024, Element iOS, Element Android, matrix-rust-sdk, vodozemac; 2018-2026. Roughly 35 related items.

- **Symptom.** 'Unable to restore session' after upgrade; silent five-minute migrations killed halfway; a migration that hangs then leaves the DB unopenable; byte-array type errors after upgrade; downgrade breaks decryption; migration fails when SQLite disables double-quoted strings.
- **Root cause.** Heuristic-triggered migrations on half-initialised stores (element-web#27447); old libolm pickle formats (#27449); serialisation changes breaking rows (#26837, matrix-rust-sdk#4500); no progress (#26865, #26948); downgrades (#29774); non-standard SQL quoting (matrix-rust-sdk#6647); libolm counter off-by-one (vodozemac#382); keys left in legacy store (element-android#8814).
- **Triggers.** Major upgrades, downgrades, system SQLite compile options.
- **What was tried.** Conservative triggers, format support, fixes per wave. Waves in 2018, 2024, 2026.
- **Fabric invariant.** Explicit integer schema version; numbered, transactional, idempotent migrations run only from known versions with an explicit initialised marker; refuse to open newer schemas without writing; fixtures for every released schema tested on every path; standard SQL tested against macOS system SQLite compile options; long migrations show progress and resume.
- **Regression test.** Open each historical fixture: migrates and sampled content decrypts; open a future-schema fixture: refusal and unchanged file hash; run migrations under DQS-disabled semantics in CI.
- **Evidence.** [element-hq/element-web#27423](https://github.com/element-hq/element-web/issues/27423), [element-hq/element-web#27447](https://github.com/element-hq/element-web/issues/27447), [element-hq/element-web#27449](https://github.com/element-hq/element-web/issues/27449), [element-hq/element-web#26837](https://github.com/element-hq/element-web/issues/26837)

#### C8. Several processes mutate crypto state concurrently

ARCHITECTURAL. Affected: Element Web tabs 2016-2023, Element iOS NSE/share extension 2021-2024, Element X iOS 2023-2026, Cinny, Element Call. Roughly 30 related items.

- **Symptom.** UTDs after using the share extension or after NSE pushes, wedged Olm sessions, duplicate Olm ratchet keys, forgotten one-time keys.
- **Root cause.** Each process loaded, mutated and wrote back crypto objects with no exclusion: two tabs persisting different OTK sets and clobbering inbound sessions (element-web#2325); NSE-stored sessions missing in the app (element-ios#5426); share extension Megolm index reuse (element-ios#7499); NSE encrypting key-request replies (element-ios#7751); 118 duplicate Olm ciphertexts from unsafe read-modify-write (element-meta#2302).
- **Triggers.** Extensions, NSE, tabs, background workers.
- **What was tried.** Per-store locks added, NSE race test (matrix-rust-sdk#3343); Element iOS removed extensions (element-ios#7618). Every new process reintroduced it.
- **Fabric invariant.** Exactly one process holds the crypto-owner role; only it encrypts, decrypts Olm, changes OTKs, device tracking, outbound sessions or sync position, each as a read-modify-write inside a single SQLite write transaction; non-owners only read committed data and submit work via a durable request queue.
- **Regression test.** App, agent and a harness process on one store for 10 minutes, all sending/decrypting/rotating while ownership hands over every few seconds; nio decrypts all, no duplicate Megolm (session,index) or Olm (ratchet key, chain index), and an audit table shows no non-owner writes.
- **Evidence.** [element-hq/element-web#2325](https://github.com/element-hq/element-web/issues/2325), [element-hq/element-ios#5426](https://github.com/element-hq/element-ios/issues/5426), [element-hq/element-ios#7499](https://github.com/element-hq/element-ios/issues/7499), [element-hq/element-ios#7751](https://github.com/element-hq/element-ios/issues/7751)

#### C9. Credentials survive while the crypto store is lost, so the device gets new identity keys

ARCHITECTURAL. Affected: Element X iOS, Element iOS, Element Web/Desktop, RiotX, riot-android, Synapse; 2017-2024. Roughly 25 related items.

- **Symptom.** After an update, full disk or OS cache purge, the app logs in as the same device ID with new identity keys; others refuse or UTD; history gone.
- **Root cause.** Token/device ID stored separately from the crypto store; when the store vanished the SDK made a new Olm account for the old device ID: databases in Library/Caches purged by iOS (element-x-ios#389), Realm store vanished on full disk (element-ios#2361), IndexedDB evicted while localStorage stayed (element-web#12410), device key changed on every update (element-web#6808); Synapse keeps stale signatures on device-ID reuse (synapse#17376); leftover store blocking next login (matrix-rust-sdk#3270).
- **Triggers.** Disk pressure, cache purges, browser eviction, upgrades, partial logouts.
- **What was tried.** Storage moved out of caches; consistency checks; no structural coupling. 2017-2024 across platforms.
- **Fabric invariant.** Credentials and crypto store are one unit: tokens and device ID stored sealed inside the account store, which records its (user, device); a missing or unreadable store with other session traces never yields a new Olm account for that device ID (log in as a new device instead); store in Application Support, never Caches/tmp; logout deletes it; login refuses a store bound to another device.
- **Regression test.** Delete the account database keeping everything else; on launch no /keys/upload with new identity keys for the old device, user asked to log in, new device ID, nio sees the old device removed; leftover-store variant discarded rather than failing.
- **Evidence.** [element-hq/element-x-ios#389](https://github.com/element-hq/element-x-ios/issues/389), [element-hq/element-ios#2361](https://github.com/element-hq/element-ios/issues/2361), [element-hq/element-web#12410](https://github.com/element-hq/element-web/issues/12410), [element-hq/element-web#6808](https://github.com/element-hq/element-web/issues/6808)

#### C10. Ratchet state and sync position not persisted atomically and durably

ARCHITECTURAL. Affected: All Element clients; IndexedDB and SQLite backends; 2016-2026. Roughly 20 related items.

- **Symptom.** Lost to-device after restart, wedged sessions after crash/power cut, forgotten OTKs, backup reset not resumed after refresh, half-wiped storage after an interrupted logout ('no pickle key found').
- **Root cause.** Effects belonging together committed separately or not durably: sync token before to-device (element-meta#762); lost session writes (matrix-rust-sdk#3975) under relaxed IndexedDB durability (#3354, element-meta#2302); OTKs uploaded then forgotten (#1415); non-resumable mass transactions (element-web#26892); logout destroys key, waits on network, then clears storage (element-web#35064).
- **Triggers.** Crashes, kills, power loss, users quitting during logout.
- **What was tried.** Transactional to-device in Rust; durability and logout journaling still open. Chronic.
- **Fabric invariant.** Crypto DB in WAL with synchronous=FULL; a sync response's crypto effects and new position commit together; encryption plus outbox enqueue in one transaction with nothing leaving before commit; destructive multi-step operations (logout, reset) journaled with idempotent steps resumed at launch.
- **Regression test.** 1,000 iterations of random batch from nio, random send, kill -9 at a random instant; after each restart check invariants (position vs applied effects, Olm agreement with nio, no orphan outbox) and final decryptability; kill at each logout step and assert the next launch completes the wipe.
- **Evidence.** [element-hq/element-meta#762](https://github.com/element-hq/element-meta/issues/762), [matrix-org/matrix-rust-sdk#3975](https://github.com/matrix-org/matrix-rust-sdk/issues/3975), [matrix-org/matrix-rust-sdk#3354](https://github.com/matrix-org/matrix-rust-sdk/issues/3354), [element-hq/element-meta#2302](https://github.com/element-hq/element-meta/issues/2302)

#### C11. Lease-based cross-process locks fail under suspension and drop

ARCHITECTURAL. Affected: matrix-rust-sdk (Element X iOS) 2023-2026; directly relevant to Fabric's planned app/agent lease lock. Roughly 15 related items.

- **Symptom.** Despite the lock, the app and NSE issue overlapping encryption syncs with the same pos/since; flaky lease tests; lock released while a guard is alive.
- **Root cause.** Lease row renewed by a background task: overlapping requests showed no exclusion (matrix-rust-sdk#3313, open two years); a suspended holder resumes after lease expiry and keeps writing without refreshing (#6404); dropping the lock released it while guards lived (#6674); duplicate lease logic in crypto (#6269); lock not covering request-to-response, so shared pos disabled (#2525).
- **Triggers.** Process suspension (on macOS: App Nap, sleep/wake, SIGSTOP, debugger), clock jumps, load.
- **What was tried.** Dirty-flag reloads, guard fixes, unified API 2025-2026. Two years of follow-up fixes.
- **Fabric invariant.** Ownership uses a kernel-released OS lock (flock/fcntl), never wall-clock leases; ownership changes only by voluntary release or holder death (a live holder is never displaced by timeout); a monotonic fencing generation in the DB is compared in every owner write transaction; lock scope covers request construction, network call and response commit.
- **Regression test.** SIGSTOP the owner for 2 minutes while the other process requests ownership: no takeover, no writes; SIGCONT completes normally; SIGKILL the owner: other process acquires within 1 s and bumps generation, writes with the old generation rejected; ±2 h clock jumps change nothing.
- **Evidence.** [matrix-org/matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313), [matrix-org/matrix-rust-sdk#6404](https://github.com/matrix-org/matrix-rust-sdk/issues/6404), [matrix-org/matrix-rust-sdk#6674](https://github.com/matrix-org/matrix-rust-sdk/pull/6674), [matrix-org/matrix-rust-sdk#6269](https://github.com/matrix-org/matrix-rust-sdk/issues/6269)

#### C12. Two sync consumers or two app instances run for one device

ARCHITECTURAL. Affected: Element Web/Desktop 2016-2024, Element Call, Element Android. Roughly 15 related items.

- **Symptom.** Call participants vanish; verification/E2EE misbehave with a background tab; after a Windows update the old process holds the DB lock and the new version thinks the session is lost; Desktop and Nightly fight over keys.
- **Root cause.** Two loops consumed and acknowledged one to-device stream (element-web#21039), stray proxy poller (#27426), lingering old-version process holding the store (#32336), channels sharing state (#15432); single-tab lock only in 2023 (#26182).
- **Triggers.** Multiple tabs/instances, updates, release channels, app plus agent.
- **What was tried.** Single-tab lock 2023. 2016-2024.
- **Fabric invariant.** The owner lock guarantees a single sync loop per account device across all copies of Fabric.app, debug/release builds and app plus agent; a second instance attaches as non-owner or activates the first and exits; updates stop the old agent, the lock records the build version, and no process writes to a store migrated by a newer build.
- **Regression test.** Launch two app copies from different paths plus the agent; nio sends 100 to-device messages; exactly one long-poll per device in the proxy log and all 100 applied exactly once.
- **Evidence.** [element-hq/element-web#21039](https://github.com/element-hq/element-web/issues/21039), [element-hq/element-web#27426](https://github.com/element-hq/element-web/issues/27426), [element-hq/element-web#32336](https://github.com/element-hq/element-web/issues/32336), [element-hq/element-web#15432](https://github.com/element-hq/element-web/issues/15432)

#### C13. A restored, copied or transferred store rolls back Olm state

ARCHITECTURAL. Affected: Riot/Element Web, riot-android, Element iOS, Element X Android, homeservers; 2017-2024 (macOS: Time Machine, Migration Assistant). Roughly 12 related items.

- **Symptom.** After restoring a device or browser from backup or transferring to a new phone, Olm with peers is broken and verification never completes; keys and contents copied into iCloud/Google backups.
- **Root cause.** Double Ratchet cannot survive rollback (element-web#3822); platform backups copied stores (riot-android#949, element-ios#5498 fixed by matrix-ios-sdk#1361); device-to-device transfer allowed (element-x-android#3465); migrated phones never verifying (element-x-android#2356); server-side analogue re-issues OTKs (element-meta#2155).
- **Triggers.** OS restore, device migration, cloud backup.
- **What was tried.** Backup exclusions added; no rollback detection. 2017-2024.
- **Fabric invariant.** Store holds a random instance ID and monotonic write counter mirrored in a ThisDeviceOnly non-synchronisable Keychain item; on open, a counter behind the Keychain copy or a mismatched instance ID marks the store untrusted for Olm (read-only history, log in as a new device, recover from backup); store excluded from iCloud and synced folders.
- **Regression test.** Copy the data dir, exchange 10 messages with nio, restore the copy: Fabric detects rollback, sends nothing with old Olm sessions or OTKs, logs in as a new device and recovers history from backup; copying to a fresh macOS user behaves the same.
- **Evidence.** [element-hq/element-web#3822](https://github.com/element-hq/element-web/issues/3822), [element-hq/riot-android#949](https://github.com/element-hq/riot-android/issues/949), [element-hq/element-ios#5498](https://github.com/element-hq/element-ios/issues/5498), [matrix-org/matrix-ios-sdk#1361](https://github.com/matrix-org/matrix-ios-sdk/pull/1361)

#### C14. In-memory caches go stale after another process writes

ARCHITECTURAL. Affected: Element X iOS, Element iOS, matrix-rust-sdk; 2023-2026. Roughly 10 related items.

- **Symptom.** Olm sessions wedge when control switches between app and NSE; 'already exists' OTK loops; keys received by the notification process never trigger redecryption in the app.
- **Root cause.** Per-process caches of account/sessions/OTKs not invalidated after the other process advanced them (matrix-rust-sdk#3110 fixed by #3338; element-ios#7790 fixed on foreground by matrix-ios-sdk#1854); 'already exists' fixed by force-reload (#6206); state store caches not reloadable (#2472).
- **Triggers.** Handover between processes.
- **What was tried.** Cache clearing on regeneration and on foreground. Same bug in Element iOS and Element X.
- **Fabric invariant.** Caches of persisted state are keyed by the DB change counter (PRAGMA data_version or a generation row) checked at each transaction start; crypto secrets are not cached across transactions at all.
- **Regression test.** Agent receives a new Olm session from nio; ownership moves to the app; nio sends the next Olm message; app decrypts without restart; repeat 100 times with random handover timing.
- **Evidence.** [matrix-org/matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110), [matrix-org/matrix-rust-sdk#3338](https://github.com/matrix-org/matrix-rust-sdk/pull/3338), [element-hq/element-ios#7790](https://github.com/element-hq/element-ios/issues/7790), [matrix-org/matrix-ios-sdk#1854](https://github.com/matrix-org/matrix-ios-sdk/pull/1854)

#### C15. App keeps running with a broken crypto store, or treats transient errors as permanent

ARCHITECTURAL. Affected: Element Android Rust crypto, Element Web, Element iOS; 2020-2024. Roughly 10 related items.

- **Symptom.** With AEAD errors from the crypto store, messages kept being sent without shared keys; CPU burned logging store failures every 20 s; a closing IndexedDB connection became a permanent UTD; 'cannot create crypto' crashes.
- **Root cause.** Store errors neither classified nor wired to behaviour (element-android#8785, element-web#26703, #14174, #23792, element-ios#7699).
- **Triggers.** Corrupted stores, transient I/O failures, key mismatches.
- **What was tried.** Ad hoc. Persistent.
- **Fabric invariant.** Store errors are typed: transient (retry with backoff, never recorded as a decryption or send outcome) vs fatal (stop sync and encrypted sends, show recovery); an encrypted send never proceeds if key distribution failed.
- **Regression test.** Inject a write failure into key distribution: message not sent and shows failure; inject corruption at startup: recovery screen and no network sends.
- **Evidence.** [element-hq/element-android#8785](https://github.com/element-hq/element-android/issues/8785), [element-hq/element-web#26703](https://github.com/element-hq/element-web/issues/26703), [element-hq/element-web#14174](https://github.com/element-hq/element-web/issues/14174), [element-hq/element-web#23792](https://github.com/element-hq/element-web/issues/23792)

### sync-correctness-and-state

Domain report: [failure-modes/sync-correctness-and-state.md](failure-modes/sync-correctness-and-state.md) (1382 matching complaints).

#### C16. Sync loop dies or stalls silently

ARCHITECTURAL. Affected: riot-android 2017-2018, element-web 2018-2024, matrix-js-sdk 2022, Element X 2023-2026, matrix-rust-sdk 2025. Roughly 150 related items.

- **Symptom.** Rooms stop updating with no offline banner or spinner; only noticed because another device is ahead; restart required.
- **Root cause.** Unsupervised async chain: exceptions, store errors (disk full closing IndexedDB, element-web#18895), deadlocks (element-x-android#1235, rust-sdk#5091 handler re-entering under sync lock), bounded channel blocking main thread (element-x-ios#998), background task stop racing foreground sync (element-x-ios#3478), sync service Terminated after M_UNKNOWN_POS (element-x-android#7692, 2026).
- **Triggers.** Suspend/resume, network changes, disk full/locked DB, lifecycle callbacks racing, handlers re-entering SDK.
- **What was tried.** Per-incident fixes in every client; element-web#19374 'no UI indication when stuck' open since 2021. Every client generation, still new instances in 2026.
- **Fabric invariant.** Supervisor never lets sync terminate while session valid; every failure is a classified retry; last-successful-sync published to UI and logs; watchdog restarts after 2x long-poll without completion; no handlers under the sync write lock.
- **Regression test.** Proxy: hang a /sync forever, 500 HTML, SQLITE_FULL via test hook, process paused 10 min; after each fault clears a nio message arrives within 2 polls, and UI showed stale/offline during the fault.
- **Evidence.** [element-hq/element-web#26608](https://github.com/element-hq/element-web/issues/26608), [element-hq/element-web#18895](https://github.com/element-hq/element-web/issues/18895), [element-hq/riot-android#2125](https://github.com/element-hq/riot-android/issues/2125), [element-hq/element-x-ios#3478](https://github.com/element-hq/element-x-ios/issues/3478)

#### C17. Lazy-loaded membership stale after gaps; Synapse behaviour encoded as protocol

ARCHITECTURAL. Affected: element-web 2018-2026, riot-android 2018, element-ios 2018, synapse 2018-2026. Roughly 120 related items.

- **Symptom.** Members missing, 'Empty room', joined users shown as invited, and encrypted messages sent without keys for unknown members (UTDs).
- **Root cause.** Cached LL member set assumed valid across gappy syncs; Synapse disabled LL on gappy syncs to hide the client bug (matrix-org/synapse#3840), so Conduit-family servers (tuwunel) expose it (element-web#27285); state_after + leave/rejoin still drops membership (synapse#19478, element-meta#3315 in 2026).
- **Triggers.** Gappy incremental syncs, leave/rejoin or kick/reinvite while offline, clear cache, non-Synapse servers, first message in new DM.
- **What was tried.** Server-side workaround 2018, per-symptom patches, MSC4222 2024. 2018, 2022 (DM UISIs element-web#20962), 2024, 2026.
- **Fabric invariant.** Megolm recipient set never derived from a lazy subset; rooms track members-complete-as-of-position; any later gap invalidates it and encrypted send refreshes membership first.
- **Regression test.** tuwunel: Fabric (LL on) loads members, goes offline; Carol joins and Bob sends 50 messages; Fabric reconnects and sends encrypted; Carol decrypts. Repeat with Carol leave+rejoin in the gap.
- **Evidence.** [element-hq/element-web#7211](https://github.com/element-hq/element-web/issues/7211), [matrix-org/synapse#3840](https://github.com/matrix-org/synapse/pull/3840), [element-hq/element-web#27285](https://github.com/element-hq/element-web/issues/27285), [element-hq/element-web#20962](https://github.com/element-hq/element-web/issues/20962)

#### C18. Sync position persisted separately from the data it acknowledges

ARCHITECTURAL. Affected: element-web/matrix-js-sdk 2016-2022, element-android 2022, element-ios 2021-2022, matrix-rust-sdk 2023, sliding-sync proxy 2022-2024. Roughly 60 related items.

- **Symptom.** After crash/kill/upgrade/tab eviction mid-sync, to-device room keys and events from the interrupted batch are gone: permanent UTDs, silent holes (12h of history missing).
- **Root cause.** since/pos/to-device tokens are acknowledgements (server deletes to-device on ack) but were persisted before or independently of durable processing: token saved before to-device decrypted (element-meta#762), token in localStorage with data in IndexedDB (element-web#12131), to-device token in a store the NSE could not share (rust-sdk#2323), proxy sequence reset deletes new to-device (sliding-sync#448).
- **Triggers.** Process killed between response and commit, OS background termination, sleep mid-sync, store write failing while token write succeeds, second process sharing the store, migrations dropping one store.
- **What was tried.** Per-client patches tied to store layout of the day (js-sdk#604, persisted to-device queue element-meta#673, rust-sdk#2323); no single invariant. Returned with every new store or process: web 2016-2022, iOS NSE 2021-2022, proxy 2022-2024, Element X 2023.
- **Fabric invariant.** New position token and every durable effect of that response (events, state, account data, receipts, to-device, Olm/Megolm changes) commit in one SQLite transaction; token read only from that DB; redelivery is idempotent.
- **Regression test.** Fault injection: nio shares a Megolm session and sends 5 messages; SIGKILL Fabric at N points (body received, mid-decrypt, after writes, before/after commit); restart; all 5 decrypt exactly once and stored token equals last committed next_batch.
- **Evidence.** [element-hq/element-meta#762](https://github.com/element-hq/element-meta/issues/762), [element-hq/element-web#23113](https://github.com/element-hq/element-web/issues/23113), [element-hq/element-web#12131](https://github.com/element-hq/element-web/issues/12131), [matrix-org/matrix-rust-sdk#2323](https://github.com/matrix-org/matrix-rust-sdk/pull/2323)

#### C19. More than one consumer acknowledging the same device's sync stream

ARCHITECTURAL. Affected: element-web 2022-2024, element-call 2022, matrix-rust-sdk/Element X iOS 2024. Roughly 45 related items.

- **Symptom.** To-device messages stolen by another tab, proxy or process: UTDs, broken verification and calls.
- **Root cause.** To-device is a per-device queue deleted on ack; second sync loops race for it: two tabs (element-web#21039), merely calling the SS endpoint started a proxy poller consuming to-device (element-web#27426), SSS/proxy switch reused the wrong since token (rust-sdk#3993), app/NSE cross-process lock did not exclude concurrent syncs (rust-sdk#3313).
- **Triggers.** Multiple windows/processes, app+agent overlap during handover, protocol switches, lease expiring mid-request.
- **What was tried.** Bolted-on single-window lock (itself caused element-web#28168), cross-process lock with generation counters and later dirty-lock handling. Web tabs 2022, proxy 2024, Element X NSE 2024.
- **Fabric invariant.** At most one request able to ack the device's streams is in flight across all Fabric processes; handover only between requests; tokens tagged with issuing protocol/endpoint and never cross-used.
- **Regression test.** Proxy counts concurrent /sync per token; 50 app/agent handovers (quit, launch, kill) while nio sends a key+message every 500 ms; assert concurrency never >1, zero UTDs, each message delivered/notified exactly once.
- **Evidence.** [element-hq/element-web#21039](https://github.com/element-hq/element-web/issues/21039), [element-hq/element-web#27426](https://github.com/element-hq/element-web/issues/27426), [matrix-org/matrix-rust-sdk#3993](https://github.com/matrix-org/matrix-rust-sdk/issues/3993), [matrix-org/matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313)

#### C20. Sync responses applied non-atomically or on the UI thread

ARCHITECTURAL. Affected: element-web 2017/2021/2024, matrix-js-sdk 2025, hydrogen-web 2020-2021, matrix-rust-sdk 2024-2025. Roughly 40 related items.

- **Symptom.** Room list trickles and bounces for 20-30 s after wake, UI freezes seconds on save, sync bricked by aborted transaction, partial state persisted (a DM not known to be encrypted, sent in clear).
- **Root cause.** Incremental per-room emission (element-web#27360), accumulator serialized on main thread (js-sdk#4961), per-member refresh storms (element-web#3856), single IDB transaction aborted by one constraint violation bricking sync (hydrogen-web#180/#50), event cache fed via broadcast so iterations can't be retried (rust-sdk#5500), sync processing exception persisted partial DM state without m.room.encryption (element-web#19705).
- **Triggers.** Large catch-up syncs, many rooms, crypto interleaved with state, browser/OS aborts on sleep.
- **What was tried.** Unfixed in Element Web; Hydrogen proposed worker sync; Rust meta issue open. 2017 through 2025 across three SDKs.
- **Fabric invariant.** One response = one background transaction; UI sees a new immutable snapshot only after commit; item-level constraint issues handled inside the transaction; no JSON/DB work on the main thread.
- **Regression test.** 500-room account, 300 rooms updated offline; reconnect; observer gets exactly one snapshot, main-thread hangs <50 ms; duplicate event in response still commits; injected processing fault persists nothing and a new encrypted DM is known encrypted before any send.
- **Evidence.** [element-hq/element-web#27360](https://github.com/element-hq/element-web/issues/27360), [matrix-org/matrix-js-sdk#4961](https://github.com/matrix-org/matrix-js-sdk/issues/4961), [element-hq/element-web#3856](https://github.com/element-hq/element-web/issues/3856), [element-hq/hydrogen-web#180](https://github.com/element-hq/hydrogen-web/issues/180)

#### C21. Gap detection trusts the limited flag or a wrong heuristic

ARCHITECTURAL. Affected: matrix-rust-sdk 2023-2026, sliding-sync proxy 2023, synapse 2024. Roughly 35 related items.

- **Symptom.** Messages silently missing between runs with no spinner, or a gap inserted on every sync so the cache never serves history.
- **Root cause.** limited is a hint (absent in early SS, emulated by rust-sdk#2278); 'all events duplicates => drop gap' heuristic broke when own sent events were cached, discarding history (rust-sdk#6190, 2026); thread cache inserted a gap every sync (rust-sdk#7036); proxy lost burst messages across reconnect (sliding-sync#56).
- **Triggers.** limited:false with non-connecting batch, syncs containing only own events, burst sends across reconnect, redaction floods.
- **What was tried.** Heuristic patched repeatedly; contiguity model never changed. 2023, 2025, 2026 in the same SDK.
- **Fabric invariant.** Contiguity is proven by event-ID overlap or matching recorded token, never assumed; own/local events never count as evidence.
- **Regression test.** Proxy rewrites limited:true to false on a sync that skipped 30 events: Fabric still records a gap and recovers all 30; sync containing only Fabric's own event after a gap keeps the gap.
- **Evidence.** [matrix-org/matrix-rust-sdk#6190](https://github.com/matrix-org/matrix-rust-sdk/pull/6190), [matrix-org/matrix-rust-sdk#7036](https://github.com/matrix-org/matrix-rust-sdk/issues/7036), [matrix-org/matrix-rust-sdk#2278](https://github.com/matrix-org/matrix-rust-sdk/pull/2278), [matrix-org/matrix-rust-sdk#1742](https://github.com/matrix-org/matrix-rust-sdk/issues/1742)

#### C22. Account data whole-object writes clobber newer server state

local. Affected: matrix-rust-sdk/Element X 2023-2024, matrix-react-sdk 2019. Roughly 10 related items.

- **Symptom.** Users' DM lists wiped across accounts; settings and accepted terms reverting.
- **Root cause.** Read-modify-write PUT of m.direct without a successful fresh GET, or after the previous value failed to decode (rust-sdk#3410, #3634, element-meta#2035); terms overwritten not appended (react-sdk#3388).
- **Triggers.** Account data not yet synced at startup, malformed data from other clients, concurrent device updates.
- **What was tried.** Guard added per call site in 2024. 2019 and 2023-2024.
- **Fabric invariant.** Single account-data RMW helper: requires latest value, refuses to write if current value undecodable, minimal merge preserving unknown keys verbatim, re-read after write.
- **Regression test.** nio sets m.direct with 20 entries incl. one malformed; Fabric starts with account data held back and starts a DM; PUT contains all 21 entries or waits.
- **Evidence.** [matrix-org/matrix-rust-sdk#3410](https://github.com/matrix-org/matrix-rust-sdk/issues/3410), [element-hq/element-meta#2035](https://github.com/element-hq/element-meta/issues/2035), [matrix-org/matrix-rust-sdk#3634](https://github.com/matrix-org/matrix-rust-sdk/pull/3634), [matrix-org/matrix-rust-sdk#3770](https://github.com/matrix-org/matrix-rust-sdk/issues/3770)

### storage-cache-migrations-data-loss

Domain report: [failure-modes/storage-cache-migrations-data-loss.md](failure-modes/storage-cache-migrations-data-loss.md) (2187 matching complaints).

#### C23. No self-healing: 'clear cache and reload' is the universal fix

ARCHITECTURAL. Affected: All clients 2016-2026 (229 issues mention clearing cache; element-web Z-Cache-Confusion label). Roughly 200 related items.

- **Symptom.** Missing room names, vanished DMs, left rooms reappearing, Matrix HQ missing, rooms lost on iOS, undeletable duplicates, wrong member counts, all fixed only by wiping the cache. Clearing the cache itself zeroes membership counts or loses avatars.
- **Root cause.** The local store is a write-behind copy never re-validated. Incremental sync sends only deltas, so wrong values persist forever. No per-room repair. Back-pagination mutated live state via a shared mutable object (matrix-ios-sdk#906).
- **Triggers.** Any of the divergence causes (partial syncs, upgrades, state resets, crashes)
- **What was tried.** Per-symptom repairs (recreate summaries, don't clear the store on a missing token). No general resync. 2016-2026
- **Fabric invariant.** Detectable inconsistencies (missing create, member count mismatch, unknown encryption, duplicate IDs, name disagreeing with the summary) trigger automatic per-room resync (/state plus latest chunk, atomic replace with a gap). Manual 'Repair room'. Global wipe never required. Immutable snapshots.
- **Regression test.** Delete name and encryption rows and zero the member count for room R: automatic resync within one sync cycle, other rooms untouched. Back-paginating 500 events leaves the live state hash unchanged.
- **Evidence.** [element-hq/element-web#8246](https://github.com/element-hq/element-web/issues/8246), [element-hq/element-web#7843](https://github.com/element-hq/element-web/issues/7843), [element-hq/element-web#8136](https://github.com/element-hq/element-web/issues/8136), [element-hq/element-ios#5924](https://github.com/element-hq/element-ios/issues/5924)

#### C24. Schema migrations slow with no feedback, block launch, half-applied, can't downgrade

ARCHITECTURAL. Affected: element-web 2018-2026, element-android 2020-2025, Element X 2025. Roughly 150 related items.

- **Symptom.** A 5-minute silent migration. Migration to Rust failed with 'Unable to load session'. A half-initialised legacy store breaks restore. An upgrade rolled back for a serialization mismatch. RealmMigrationNeededException at launch. ANRs from migrations in onCreate. Rooms vanish after upgrade. Fails after a browser downgrade. 'A newer version already ran' leads to a wipe offer.
- **Root cause.** Non-transactional, non-idempotent migrations on the launch thread, untested against real old stores, with 'refuse and wipe' for version skew.
- **Triggers.** App upgrades or downgrades, OS reinstall keeping the profile, partial previous runs
- **What was tried.** Per-incident fixes and background migration UI on Android. Every major release cycle
- **Fabric invariant.** Numbered transactional idempotent migrations off the main thread with progress UI. Fixture DBs from every released schema tested in CI. Newer schema opens read-only, never wiped. Copy-on-migrate for risky changes.
- **Regression test.** Migrate a fixture of each prior schema: equivalence and under 1 s per 100k events. Kill mid-migration: completes intact. user_version+1: read-only, no writes or deletion.
- **Evidence.** [element-hq/element-web#26865](https://github.com/element-hq/element-web/issues/26865), [element-hq/element-web#27447](https://github.com/element-hq/element-web/issues/27447), [matrix-org/matrix-js-sdk#4218](https://github.com/matrix-org/matrix-js-sdk/pull/4218), [element-hq/element-web#26837](https://github.com/element-hq/element-web/issues/26837)

#### C25. Sync persistence not atomic: the token advances without the data

ARCHITECTURAL. Affected: riot-android 2017, element-web 2017-2024, element-ios 2022, hydrogen 2020-2021. Roughly 80 related items.

- **Symptom.** Restarting while processing m.room_key drops it, causing permanent UTDs. Rooms persisted with partial state forever. A DM without m.room.encryption after a crash sends plaintext. Browser-aborted transactions on suspend brick sync. DM status lost after OOM. The NSE fails to persist Megolm sessions.
- **Root cause.** 'The sync token is persisted before all to_devices have been processed' (element-meta#762, Z-Chronic). Room state, timeline, crypto and the token lived in different stores written at different times.
- **Triggers.** Quit, crash or update mid-processing, OS suspend, killed background process, disk full, exceptions
- **What was tried.** Ordering patches per platform (Android saves the token after to-device processing; iOS replays cached syncs). Meta closed in 2024. 2017-2024
- **Fabric invariant.** One SQLite transaction per sync response: state, timeline and gaps, account data, receipts, Olm/Megolm changes, key imports and next_batch. The token advances iff commit. Idempotent replay.
- **Regression test.** SIGKILL hook at random points in sync processing, 200 iterations with nio sending new-session encrypted messages. All decryptable, state hash equals /state, no missing or duplicate events.
- **Evidence.** [element-hq/element-meta#762](https://github.com/element-hq/element-meta/issues/762), [element-hq/element-web#23113](https://github.com/element-hq/element-web/issues/23113), [element-hq/element-web#16749](https://github.com/element-hq/element-web/issues/16749), [element-hq/element-web#19705](https://github.com/element-hq/element-web/issues/19705)

#### C26. Write failures (disk full, quota, I/O) silent or misinterpreted

ARCHITECTURAL. Affected: element-web 2017-2026, element-call 2023. Roughly 60 related items.

- **Symptom.** Sync stops silently when the disk is full. Write failures are fatal with undefined behaviour up to data loss. A full IndexedDB makes encryption show as disabled and blocks encrypted sends. Keys lost when the disk is full. A failed token write dooms the session.
- **Root cause.** Fire-and-forget or swallowed writes. Reads after a failed write return 'absent', treated as legitimate state.
- **Triggers.** Disk full, quota, private browsing, I/O errors
- **What was tried.** Partial listeners (js-sdk LocalStorageErrorEventListener). Still open (element-web#18423). 2017-2026
- **Fabric invariant.** Typed write results. Failure aborts the transaction, stops sync advancing and raises a visible StorageHealth.degraded state. Absence only from explicit rows. Free-space checks before large operations.
- **Regression test.** Store on a 64 MB disk image filled during sync: sync pauses, no NotEncrypted state appears, keys readable, resume without loss after freeing space.
- **Evidence.** [element-hq/element-web#18895](https://github.com/element-hq/element-web/issues/18895), [element-hq/element-web#18423](https://github.com/element-hq/element-web/issues/18423), [element-hq/element-web#6120](https://github.com/element-hq/element-web/issues/6120), [element-hq/element-web#4014](https://github.com/element-hq/element-web/issues/4014)

#### C27. Multiple processes or tabs sharing one store: stale caches, leases expiring during suspension, 'database is locked', one process clearing another's data

ARCHITECTURAL. Affected: element-web 2016-2023, element-desktop 2023, element-ios/matrix-ios-sdk 2022-2024, rust-sdk 2024-2026, Element X. Roughly 60 related items.

- **Symptom.** Olm races across tabs. LL state corrupted by two tabs. 'Running in another tab' after upgrade. NSE key reuse. The background store cleared the main store. App and NSE both ran encryption syncs, causing duplicate OTKs and UTDs. Thousands of 'database is locked' errors causing in-memory/on-disk timeline divergence. A lock change worsened OTK duplication and was reverted.
- **Root cause.** Each process kept in-memory caches that went stale after another's writes ('dirty' locks only in 2025). Lease locks are unsafe when the holder is suspended past expiry and resumes writing (rust-sdk#6404). The state store had no cache-reload path. SQLite read-to-write upgrades.
- **Triggers.** App plus extension or agent, laptop sleep suspending the lease holder, multiple windows, SQLite contention
- **What was tried.** Three years of rust-sdk cross-process lock iterations (dirty locks, guard fixes, optional locks, revert). Element Web locked out multi-tab, then had to support it. 2016-2026
- **Fabric invariant.** A single writer with a fenced lease: ownerGeneration stored in the DB and checked inside every BEGIN IMMEDIATE write transaction. Generation change invalidates all caches. Readers read-only. WAL plus busy_timeout. Only the owner does destructive cleanup.
- **Regression test.** App plus agent for 30 minutes of nio traffic, randomly SIGSTOP the owner past the lease then SIGCONT. No stale-generation commit, no duplicate OTK upload, all messages decrypt, no SQLITE_BUSY failures.
- **Evidence.** [matrix-org/matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313), [matrix-org/matrix-rust-sdk#6404](https://github.com/matrix-org/matrix-rust-sdk/issues/6404), [matrix-org/matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362), [matrix-org/matrix-rust-sdk#6482](https://github.com/matrix-org/matrix-rust-sdk/issues/6482)

#### C28. Monolithic cache blobs: size limits, failures to persist, slow startup

ARCHITECTURAL. Affected: element-web 2015-2026, matrix-ios-sdk 2017-2025. Roughly 40 related items.

- **Symptom.** 'Stopped storing syncs': serialized value 135 MB exceeds the 133 MB max. 'Unable to restore session (Failed to read large IndexedDB value)'. Firefox deadlocks loading sync data. MXFileStore commits take tens of seconds. Archiver races crash saveReceipts.
- **Root cause.** The js-sdk SyncAccumulator serialised the whole accumulated sync as one object. iOS archived whole dictionaries per commit. Size and write amplification grew with the account.
- **Triggers.** Large accounts, long-lived sessions, frequent commits
- **What was tried.** Moved to Rust crypto stores. The SyncAccumulator blob persists on web. 2017-2026
- **Fabric invariant.** A normalized relational schema with writes proportional to delta, no row over about 1 MB, startup reading only first-screen data, no global in-memory copy.
- **Regression test.** 2000 rooms and 200k events: cold start under 300 ms, incremental sync of 100 events writes under 2 MB, no row over 1 MB.
- **Evidence.** [element-hq/element-web#7147](https://github.com/element-hq/element-web/issues/7147), [element-hq/element-web#27870](https://github.com/element-hq/element-web/issues/27870), [element-hq/element-web#32893](https://github.com/element-hq/element-web/issues/32893), [element-hq/element-web#17891](https://github.com/element-hq/element-web/issues/17891)

#### C29. Store encryption keys lost or inaccessible, making the whole store unreadable

ARCHITECTURAL. Affected: element-desktop 2024-2026, element-web 2021-2026, Element X Android 2024. Roughly 40 related items.

- **Symptom.** A lost pickle key makes the token and crypto DB unreadable. A keyring backend change can't migrate. Keys unusable while the keyring is locked. DB key accessed before creation crashes launch.
- **Root cause.** Key custody in OS keyrings with no distinction between unavailable and absent, and no ordering between key and DB creation.
- **Triggers.** Keyring lock or switch, launch before unlock, first install races
- **What was tried.** Better error messages. 2021-2026
- **Fabric invariant.** DB key in the data-protection keychain shared by app and agent. A key-check value in the DB distinguishes a wrong or missing key from corruption. Unavailable waits. Absent leads to re-login keeping the device, never a wipe. Key created before DB.
- **Regression test.** errSecInteractionNotAllowed for 30 s at launch: waits then opens. errSecItemNotFound with an existing DB: specific recovery path, DB file untouched.
- **Evidence.** [element-hq/element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), [element-hq/element-web#32521](https://github.com/element-hq/element-web/issues/32521), [element-hq/element-desktop#2822](https://github.com/element-hq/element-desktop/issues/2822), [element-hq/element-web#32279](https://github.com/element-hq/element-web/issues/32279)

#### C30. Recovery UX that wipes data on error

ARCHITECTURAL. Affected: element-web 2020-2026, matrix-ios-sdk 2022, element-android 2023. Roughly 30 related items.

- **Symptom.** Dismissing an 'Unable to restore session' modal destroyed the session (P1, Sep 2026). Deleting encrypted messages offered as the fix for version skew. Error page persists after clearing the cache. The background store wipes the main store. Periodic automatic cache wipes on Android.
- **Root cause.** Destructive recovery as the default path, and destructive actions bound to dismissal.
- **Triggers.** Startup errors, version skew, corrupt stores
- **What was tried.** None systematic. 2020-2026
- **Fabric invariant.** Non-destructive options first (retry, read-only, export keys, send logs). Destructive actions need typed confirmation, are never default and never on dismissal. Export keys or confirm backup before any wipe.
- **Regression test.** For each startup error state, dismissing or closing never changes the store directory (checksums before and after).
- **Evidence.** [element-hq/element-web#35272](https://github.com/element-hq/element-web/issues/35272), [element-hq/element-web#31607](https://github.com/element-hq/element-web/issues/31607), [element-hq/element-web#24245](https://github.com/element-hq/element-web/issues/24245), [matrix-org/matrix-ios-sdk#1485](https://github.com/matrix-org/matrix-ios-sdk/pull/1485)

### message-sending-local-echo-retries

Domain report: [failure-modes/message-sending-local-echo-retries.md](failure-modes/message-sending-local-echo-retries.md) (1342 matching complaints).

#### C31. Encryption prerequisites block or wedge sending

ARCHITECTURAL. Affected: element-web 2020-2024, Element X 2023-2025. Roughly 175 related items.

- **Symptom.** 'Encrypting your message...' for minutes or forever; all E2EE sending wedged after sending during startup; one room or whole client stuck until restart.
- **Root cause.** Send path synchronously waited on /keys/query, /keys/claim and Olm setup for every device with fragile error handling: 80 s in 1,288-device room (element-web#15476/#24153); ensureOlmSessionsForDevices hang (#24612); startup send wedged sharing (#16194); OTK claims abandoned after 10 s forever (#24138); Element X stuck on dead servers (element-x-ios#1353).
- **Triggers.** Large rooms, unreachable remote servers, device-list churn, startup key queries, long offline.
- **What was tried.** Fixed only by replacing the crypto stack; Rust stack still had stuck cases (element-web#27663, element-x-android#4560). 2020 to 2025.
- **Fabric invariant.** Local echo never waits on crypto; per-room worker runs prerequisites as timed, retried, cancellable, persisted steps; slow servers affect only their recipients (skipped and retried later), never the room or other rooms.
- **Regression test.** Encrypted room incl. a recipient whose /keys/claim is blackholed: message reaches nio within seconds, stuck recipient retried; 10 messages in first 2 s after login all deliver.
- **Evidence.** [element-hq/element-web#15476](https://github.com/element-hq/element-web/issues/15476), [element-hq/element-web#24153](https://github.com/element-hq/element-web/issues/24153), [element-hq/element-web#24612](https://github.com/element-hq/element-web/issues/24612), [element-hq/element-web#16194](https://github.com/element-hq/element-web/issues/16194)

#### C32. Outgoing messages not durable from the moment of send

ARCHITECTURAL. Affected: element-web 2016-2024, Element X 2023-2025, matrix-rust-sdk 2023-2024. Roughly 150 related items.

- **Symptom.** Messages typed offline vanish after navigation, SS window changes, restart, or unverified-device races; 'lost forever'.
- **Root cause.** Pending messages lived only in memory inside the open timeline: Riot promised to persist unsent messages but didn't (element-web#7177); Element X regenerated timelines on resubscribe without unsent items (element-x-ios#1726, rust-sdk#3152), lost echoes on returning to list (#3186), lost first message in unverified-device race (#3473).
- **Triggers.** Offline send then navigation, app kill before request, timeline recreation, quota errors, send-policy errors before persistence.
- **What was tried.** Rust persistent send queue in 2024 (rust-sdk#3361/#3592/#4137), a redesign a year after Element X launch; Element Web never moved pending events out of memory. 2016 to 2025.
- **Fabric invariant.** Pressing send synchronously commits an outgoing record (room, txnId, content, relation, order, state) to SQLite before any feedback; everything reads from it; only confirmed success or explicit cancel removes it.
- **Regression test.** Offline: send 3, navigate away/back, SIGKILL; restart online: all 3 delivered exactly once in order, shown sending until confirmed.
- **Evidence.** [element-hq/element-web#7177](https://github.com/element-hq/element-web/issues/7177), [element-hq/element-x-ios#1726](https://github.com/element-hq/element-x-ios/issues/1726), [matrix-org/matrix-rust-sdk#3152](https://github.com/matrix-org/matrix-rust-sdk/issues/3152), [matrix-org/matrix-rust-sdk#3361](https://github.com/matrix-org/matrix-rust-sdk/issues/3361)

#### C33. Media sends not queued, not resumable, or sent to the wrong room

ARCHITECTURAL. Affected: element-web 2022, element-android 2023, Element X Android 2023-2025. Roughly 150 related items.

- **Symptom.** Uploads time out and delete themselves, failures not queued, endless 'Sending' spinner, cancel+resend does nothing, photo sent to the previously viewed room.
- **Root cause.** Uploads outside the message queue and bound to transient UI/navigation state (element-web#21343/#23546, element-x-android#4951/#4883, #1277 wrong room, element-android#8407); Rust queued media with dependent steps only in 2024-2025.
- **Triggers.** Slow links, backgrounding mid-upload, navigation, notification-driven navigation.
- **What was tried.** Rust send-queue media support and progress (2024-2025). 2022 to 2025.
- **Fabric invariant.** Media message = one outgoing record with persisted, individually retried, resumable steps (stage file, thumbnail, encrypt, upload thumb, upload file, send); target room captured at creation; cancellation atomic.
- **Regression test.** Throttled 5 MB upload, navigate away, SIGKILL halfway, restart: completes, lands once in original room, following text arrives after it.
- **Evidence.** [element-hq/element-web#21343](https://github.com/element-hq/element-web/issues/21343), [element-hq/element-web#23546](https://github.com/element-hq/element-web/issues/23546), [element-hq/element-x-android#4951](https://github.com/element-hq/element-x-android/issues/4951), [element-hq/element-x-android#4883](https://github.com/element-hq/element-x-android/issues/4883)

#### C34. Encrypted pending events coupled to crypto state

ARCHITECTURAL. Affected: element-web 2021/2024, element-ios 2023, element-android 2023, Element X iOS 2023. Roughly 120 related items.

- **Symptom.** Own failed message UTD after reload; offline-written messages undecryptable until /discardsession; share-extension sends cause duplicate message index; after a month offline client sends UTDs.
- **Root cause.** Encrypt-before-durable-send then decrypting own pending event with fake ID (element-web#27334); offline encryption without delivered/retried key share (element-android#8245 regression 1.5.18); two processes advancing the same outbound session (element-ios#7499/#7376, element-web#16428); sending before processing to-device/device-list backlog (element-x-ios#1524).
- **Triggers.** Offline sends, failed sends then reload, multi-process sending, long offline periods.
- **What was tried.** Per-platform; open on web. 2021 to 2024.
- **Fabric invariant.** Only the sync/crypto owner encrypts and sends; plaintext stored for pending items and echo rendered from it; encryption after catch-up and after the session's key share to current recipients succeeded; ciphertext+txnId persisted before first attempt.
- **Regression test.** Offline send in encrypted room; reconnect; first /send 503; SIGKILL; restart: plaintext shown throughout, nio decrypts, identical ciphertext/txnId on retry; agent quick reply routed to owner and decrypts.
- **Evidence.** [element-hq/element-web#27334](https://github.com/element-hq/element-web/issues/27334), [element-hq/element-android#8245](https://github.com/element-hq/element-android/issues/8245), [element-hq/element-ios#7499](https://github.com/element-hq/element-ios/issues/7499), [element-hq/element-ios#7376](https://github.com/element-hq/element-ios/issues/7376)

#### C35. Sending into a room whose state is not yet synced

ARCHITECTURAL. Affected: element-web 2016-2023, Element X iOS 2023. Roughly 20 related items.

- **Symptom.** First message in a new DM fails or Megolm session shared only with own device; send breaks after join from peek; first session after registration can't send.
- **Root cause.** Sending immediately after create/join returned, before membership/encryption state arrived via sync (element-x-ios#1093, #1275, element-web#937, #24831, #23819); rust-sdk#868 added wait-until-synced.
- **Triggers.** Create DM + immediate send, join + send, slow sync.
- **What was tried.** Wait-for-sync mechanism 2022; per-flow fixes. 2016 to 2023.
- **Fabric invariant.** Membership/encryption-changing operations resolve only when observed in store; send worker waits for own join, current m.room.encryption and complete membership before encrypting.
- **Regression test.** Create encrypted DM and send within 10 ms; nio joins 2 s later and decrypts; recipient set never only self.
- **Evidence.** [element-hq/element-x-ios#1093](https://github.com/element-hq/element-x-ios/issues/1093), [element-hq/element-x-ios#1275](https://github.com/element-hq/element-x-ios/issues/1275), [element-hq/element-web#937](https://github.com/element-hq/element-web/issues/937), [element-hq/element-web#24831](https://github.com/element-hq/element-web/issues/24831)

### e2ee-unable-to-decrypt

Domain report: [failure-modes/e2ee-unable-to-decrypt.md](failure-modes/e2ee-unable-to-decrypt.md) (1343 matching complaints).

#### C36. One-time keys desynchronise between client and server

ARCHITECTURAL. Affected: riot-android, Element Android, Element X iOS, Element Web (legacy and Rust), matrix-js-sdk third-party clients, vodozemac; 2016-2026. Roughly 120 related items.

- **Symptom.** 'One time key ... already exists' errors (modal on Element R iOS), clients hammering /keys/upload at 20 Hz, UTD on the first message of every new Olm session.
- **Root cause.** Keys generated and uploaded then forgotten after crash or concurrent store access, and retries regenerating different keys under the same IDs (matrix-rust-sdk#1415, element-web#31790); private halves evicted while still published (element-meta#2356); new keys generated before processing pending pre-key messages (element-web#2782); count semantics: missing device_one_time_keys_count never triggered uploads (element-android#3725), empty maps synthesised by internal callers read as zero causing 50-key republish per sync (matrix-js-sdk#5501); server rollback re-issuing keys (element-meta#2155); libolm-pickle import off-by-one overwriting a published key (vodozemac#382).
- **Triggers.** Crash between generate/persist/upload, two processes sharing an account, long offline, server DB restore, SDK upgrades and pickle migrations, response-shape quirks.
- **What was tried.** Ordering fix (2017), missing-count handling (2021), account-cache invalidation after 'already exists' (matrix-rust-sdk#6206, 2026), counter fix (vodozemac#383); epic element-meta#2406 proposed server checksums. Two epics nine years apart (2017, 2024) and new regressions in 2026.
- **Fabric invariant.** OTKs and fallback keys move through persisted states (generated, uploading, published, consumed); private halves commit before the upload is built and retries resend exactly the stored keys; 'already exists' with identical content is success, with different content is a fault that stops uploads and reloads; server count is Optional and read only from complete sync responses; pre-key messages processed before generating; private keys deleted only after the inbound session commits; old fallback kept until replacement published plus grace.
- **Regression test.** Kill Fabric after persisting new keys and before the upload response; restart; same key IDs re-uploaded, no loop, one upload per batch. nio claims every key (exhausting OTKs then the fallback) and sends pre-key messages; all decrypt. Proxy omits device_one_time_keys_count on to-device syncs; uploads stay spec-correct and bounded over 100 syncs.
- **Evidence.** [matrix-org/matrix-rust-sdk#1415](https://github.com/matrix-org/matrix-rust-sdk/issues/1415), [element-hq/element-meta#2406](https://github.com/element-hq/element-meta/issues/2406), [element-hq/element-meta#2155](https://github.com/element-hq/element-meta/issues/2155), [element-hq/element-meta#2356](https://github.com/element-hq/element-meta/issues/2356)

#### C37. Olm sessions wedge (ratchet forks or rolls back) and unwedging is incomplete

ARCHITECTURAL. Affected: riot-android, Element Web, Element iOS, Element X iOS/Android, Cinny, Element Call; 2016-2026. Roughly 80 related items.

- **Symptom.** All messages from one device become undecryptable (BAD_MESSAGE_MAC, 'secure channel corrupted') and keep failing after the wedge is 'fixed' because the current Megolm session was only shared over the broken channel.
- **Root cause.** Two processes with separate caches advanced the same session (matrix-rust-sdk#3110, element-ios#7790); 118 duplicate Olm ciphertexts with the same ratchet key and chain index from multiple clients (element-meta#2302); lost or non-durable session writes (matrix-rust-sdk#3975, #3354); device restore from backup rolls the ratchet back (element-web#3822); reordering past the skipped-key limit (element-web#25723); unwedging sends m.dummy but does not re-share existing Megolm sessions (element-meta#2389, #1992) and does nothing without a prior session (matrix-rust-sdk#3427).
- **Triggers.** NSE/share-extension/tab concurrency, crash or power loss after send, backup restores, reordering, call to-device traffic.
- **What was tried.** Cache invalidation (matrix-rust-sdk#3338), partial re-share after wedge (2024); durability fix proposals open; meta issue element-meta#2310 open. Recurred with every multi-process design; since 2016.
- **Fabric invariant.** Every Olm encrypt/decrypt is a read-modify-write inside one write transaction held by the single crypto owner (no stale cached copies); advanced session state commits (WAL, synchronous=FULL) before ciphertext is released or plaintext acted on; an undecryptable Olm message triggers a new session plus m.dummy even with no prior session, and all active outbound Megolm sessions are re-shared to that device (rate-limited); rolled-back or cloned stores are never used for Olm.
- **Regression test.** Kill Fabric right after a session advance commits but before the outbox sends; restart; outbox resends the identical ciphertext and nio decrypts later messages. Snapshot the data dir, exchange 10 messages, restore; Fabric refuses the restored Olm state (new device) and nio never sees a rolled-back ratchet. Delete Fabric's Olm session with nio via hook; Fabric sends m.dummy and re-shares its next Megolm session.
- **Evidence.** [element-hq/element-meta#2310](https://github.com/element-hq/element-meta/issues/2310), [matrix-org/matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110), [matrix-org/matrix-rust-sdk#3975](https://github.com/matrix-org/matrix-rust-sdk/issues/3975), [matrix-org/matrix-rust-sdk#3354](https://github.com/matrix-org/matrix-rust-sdk/issues/3354)

#### C38. Sender encrypts for a stale set of recipients (membership and device-list lag)

ARCHITECTURAL. Affected: Element Web, Element X iOS/Android, Element Call, legacy Android, Synapse; 2016-2026. Roughly 60 related items.

- **Symptom.** One recipient or their newest device cannot decrypt a sender, often right after joining, being invited or logging in; the first DM message is encrypted only for the sender's own devices.
- **Root cause.** Client-made membership changes not reflected before encrypting (matrix-js-sdk#4291, matrix-rust-sdk#3622); /members and /sync returning outdated state (synapse#18143, #16940, #19478); device lists never re-queried for new devices (element-meta#2594), empty device_lists on full sync (matrix-js-sdk#4591), no device-list updates after sliding-sync connection reset (matrix-rust-sdk#3959); sharing while a /keys/query was still pending (element-x-ios#1275, matrix-rust-sdk#5061).
- **Triggers.** Create-DM-on-first-send flows and bots, recipients logging in while sender offline, full syncs after restart, gappy syncs with lazy loading, leave/rejoin cycles, sliding-sync resets, federation delays.
- **What was tried.** Patched per case: wait for pending key queries before sharing, clear device-list cache on reset; invite race still open in js-sdk; element-meta#2411 open since 2018. Each new sync mode reintroduced it; still reported 2026 (element-meta#3315).
- **Fabric invariant.** Before sharing a room key the recipient set is authoritative: Fabric's own membership changes are applied locally immediately; every dirty or never-queried user has a completed /keys/query (bounded wait, else visible send failure); any sync-continuity loss marks all tracked device lists dirty; device lists of encrypted-room members are re-validated past a maximum age before sending; sessions rotate on leave/device removal.
- **Regression test.** Fabric creates a DM with nio and sends within 10 ms of /createRoom (before sync shows the invite); nio joins and decrypts. nio logs in a second device while Fabric is stopped; Fabric restarts with a discarded sync token and sends; the new device decrypts. Proxy strips device_lists.changed once and the clock advances past max age; Fabric re-queries before sending.
- **Evidence.** [element-hq/element-meta#2411](https://github.com/element-hq/element-meta/issues/2411), [element-hq/element-meta#2594](https://github.com/element-hq/element-meta/issues/2594), [element-hq/element-meta#3315](https://github.com/element-hq/element-meta/issues/3315), [matrix-org/matrix-js-sdk#4291](https://github.com/matrix-org/matrix-js-sdk/issues/4291)

#### C39. Outgoing key distribution is fire-and-forget (room event sent without its keys)

ARCHITECTURAL. Affected: Element Web (legacy, Rust), Element Android (legacy and Rust crypto), Element iOS; 2016-2024. Roughly 45 related items.

- **Symptom.** Sender sees the message as sent; recipients see 'Waiting for this message' indefinitely, typically after sending offline, on flaky networks or overloaded servers.
- **Root cause.** Room event and the to-device key share were independent HTTP requests with no durable link; js-sdk sendToDevice had no retry (matrix-js-sdk#1990, element-web#12851); key-share failures were only logged (element-web#23792); Element Android sent the event after reconnecting without the keys (element-android#8245, #7872); a local echo with a non-$ ID was fed to the Rust decryptor after refresh (element-web#27334).
- **Triggers.** Network loss between encrypting and sending, 5xx/timeouts on PUT /sendToDevice, app killed between requests, IndexedDB connection closing, offline composition.
- **What was tried.** Persistent to-device retry queue in js-sdk (matrix-js-sdk#2549, epic element-meta#673); Rust send queue shares keys before sending; Android offline case left open. Fixed separately on each platform because each had its own send pipeline; reports continue to 2024.
- **Fabric invariant.** Key distribution is a durable outbox: per (outbound session, recipient device) share state enum (pending, sent(index), withheld(code)) committed with the encryption; the room event is sent only after every recipient's share is sent or withheld; to-device retries with backoff and a persisted per-batch txn ID; failures are visible send failures; local echoes never go through the decryptor.
- **Regression test.** Proxy returns 500 to PUT /sendToDevice three times then passes; assert the room-event PUT follows a successful to-device PUT for that session and nio decrypts. Kill Fabric after room-key encryption before any request; restart; message delivered and decryptable. Network down, compose 3 messages, network up; all decrypt on nio.
- **Evidence.** [element-hq/element-web#12851](https://github.com/element-hq/element-web/issues/12851), [matrix-org/matrix-js-sdk#1990](https://github.com/matrix-org/matrix-js-sdk/issues/1990), [element-hq/element-meta#673](https://github.com/element-hq/element-meta/issues/673), [matrix-org/matrix-js-sdk#2549](https://github.com/matrix-org/matrix-js-sdk/pull/2549)

#### C40. Incoming to-device messages acknowledged before they are durably processed

ARCHITECTURAL. Affected: Element Web/Desktop (legacy js-sdk and Rust), Element Android, Element iOS, Element Call, sliding-sync proxy, Synapse; 2016-2026. Roughly 40 related items.

- **Symptom.** After restart, upgrade, background kill or a second tab, some senders' messages stay UTD forever; re-requesting keys does not help because the sender believes the key was delivered.
- **Root cause.** Sync token persisted before every to-device event in the batch was decrypted and its effects stored (element-meta#762); js-sdk decrypted to-device from an in-memory queue never persisted (element-web#23113); processing awaited /keys/query and then dropped the key on failure (element-web#24682); two sync consumers (tabs, stray sliding-sync proxy poller) acknowledged each other's messages (element-web#21039, #27426); parallel decryption reordered past libolm's skipped-key limit (element-web#25723). Server drops: Synapse returned 200 while dropping EDUs when workers were down (synapse#17117), replication sent empty POSITION and synchrotrons deleted 150 messages (synapse#19795).
- **Triggers.** App killed/upgraded mid-batch, large overnight backlogs, two processes syncing the same device, network loss between receive and process, sliding-sync proxy position resets, server worker outages.
- **What was tried.** Rust crypto stores to-device effects transactionally (2024); single-tab lock on web (2023); Synapse propagates errors so senders retry (synapse#17127); proxy fixes one by one. Recurred whenever a new sync path or process appeared: tabs 2016, NSE 2022, proxy 2022-2024, simplified sliding sync 2024; server-side variant still open 2026.
- **Fabric invariant.** A to-device batch's full effects and the new to-device position commit in one SQLite transaction or not at all; to-device events are processed strictly sequentially in server order; processing never awaits the network (unresolved events go to a durable pending inbox in the same transaction); exactly one sync consumer per device across all processes; re-delivery is idempotent.
- **Regression test.** Fault injection (process kill): nio sends 50 new Megolm sessions while Fabric is stopped; a test hook SIGKILLs Fabric after decrypting k of n to-device events before commit (k sampled over 20 runs); after restart all 50 sessions exist and all nio messages decrypt, and the stored position never ran ahead. Variant: proxy duplicates a sync response (assert idempotence).
- **Evidence.** [element-hq/element-meta#762](https://github.com/element-hq/element-meta/issues/762), [element-hq/element-web#23113](https://github.com/element-hq/element-web/issues/23113), [element-hq/element-web#24682](https://github.com/element-hq/element-web/issues/24682), [element-hq/element-web#21039](https://github.com/element-hq/element-web/issues/21039)

#### C41. A second process reuses a Megolm outbound session (duplicate message index)

ARCHITECTURAL. Affected: Element iOS 2021-2024 (share extension, NSE, notification reply, Siri), riot-android 2016, Element Desktop 2021, Element Web receivers. Roughly 32 related items.

- **Symptom.** 'Duplicate message index, possible replay attack' for the message after using the share extension; some clients decrypt it, Element Web refuses forever.
- **Root cause.** A second process loaded the outbound session, encrypted, and did not advance the main app's copy so the next message reused the index; the NSE encrypted key-request replies (element-ios#7751). Receivers also raised it for innocent re-delivery, re-decryption after resume and edit/original collisions (element-web#12855, #3712, matrix-ios-sdk#1408).
- **Triggers.** Any feature sending from outside the main process; retries on overloaded servers; re-decryption of previously decrypted events.
- **What was tried.** Fixed in 2021 (matrix-ios-sdk#1044), returned 2023 (element-ios#7376, #7499), then features removed (element-ios#7618); Element X routes sending through one process. Patched twice then removed; 2016-2024.
- **Fabric invariant.** Only the current crypto owner encrypts; any other component enqueues plaintext into a durable outbox drained by the owner; the outbound session's next index is advanced and committed before ciphertext leaves; receiver replay detection keys on (session, index) and records (event_id, origin_server_ts) so re-delivery and edits are never replays.
- **Regression test.** App and agent on one store both send into the same room 500 times concurrently, including during handovers; nio decrypts all and no two events share (session_id, message_index). Replay an already-decrypted event via sync twice and /context; shown once, never flagged.
- **Evidence.** [element-hq/element-ios#4104](https://github.com/element-hq/element-ios/issues/4104), [matrix-org/matrix-ios-sdk#1044](https://github.com/matrix-org/matrix-ios-sdk/pull/1044), [element-hq/element-ios#7376](https://github.com/element-hq/element-ios/issues/7376), [element-hq/element-ios#7499](https://github.com/element-hq/element-ios/issues/7499)

### unread-counts-badges-receipts

Domain report: [failure-modes/unread-counts-badges-receipts.md](failure-modes/unread-counts-badges-receipts.md) (2385 matching complaints).

#### C42. Server-computed counts trusted though wrong for E2EE and buggy in Synapse

ARCHITECTURAL. Affected: element-ios, element-x-ios 2023-2026, element-web with SSS 2025, Synapse 2016-2026. Roughly 70 related items.

- **Symptom.** App badge stuck, flickering or growing forever; disappears entirely in 2026; hundreds of uncleareable unread rooms after switching to SSS; counts changed by display name or avatar changes
- **Root cause.** Server cannot see E2EE mentions (synapse#16904/MSC4076); Synapse summary rotation dropped receipts read before first rotation inflating badges forever (synapse#19785), shared 'main' thread id hid other rooms (#20237), stale summaries trusted (#20238), main counts leaked into threads (#20109), ignored-user invites counted (#19909), left rooms counted then fix reverted, purge/retention/redaction errors, SSS without counts
- **Triggers.** Encrypted rooms, many rooms, reading before rotation, ignored users, leaving, switching sync APIs, non-Synapse servers
- **What was tried.** Server patches one by one, client stopgaps (mark all read, extra receipts), finally local computation in element-x-ios#6187 (Sept 2026) Badge broken on Element's flagship client 2023-2026
- **Fabric invariant.** All counts and aggregates computed locally from stored events, receipts and locally evaluated push rules on decrypted content; server counts never used for E2EE rooms and never override local values
- **Regression test.** [fault injection] Proxy rewrites unread_notifications to 99/42; Fabric per-room counts and dock badge equal the oracle from nio's sends and the user's reads
- **Evidence.** [element-hq/element-x-ios#2066](https://github.com/element-hq/element-x-ios/issues/2066), [element-hq/element-x-ios#3151](https://github.com/element-hq/element-x-ios/issues/3151), [element-hq/element-x-ios#6178](https://github.com/element-hq/element-x-ios/issues/6178), [element-hq/element-x-ios#6187](https://github.com/element-hq/element-x-ios/pull/6187)

#### C43. No persisted event order, so receipts are ambiguous

ARCHITECTURAL. Affected: element-web 2016-2026, matrix-rust-sdk 2022-2026. Roughly 40 related items.

- **Symptom.** Receipts not advancing until refresh; receipts shifting backwards; counts jumping when scrolling; receipts before join
- **Root cause.** Spec defines no total order (MSC4033); js-sdk appended late old events to live end so server ignored client receipts; rust SDK picked 'a' receipt then used in-memory sync order and noted it should be persisted; read marker could go backwards
- **Triggers.** Federation delays, receipts before events, backfill, gappy syncs, multiple receipt types
- **What was tried.** Heuristic orderings; MSC4033 proposed 2023 2016-2026
- **Fabric invariant.** Every stored event has a persisted room-local order key consistent with server order plus gap markers; receipts resolve to positions (stored unresolved until event known); effective receipt per (user, type, thread) never decreases
- **Regression test.** [fault injection] Proxy delays the event while own receipt arrives first: room read once event arrives; older receipt does not move position back; late federated-style event ordered consistently and counts match oracle
- **Evidence.** [element-hq/element-web#789](https://github.com/element-hq/element-web/issues/789), [element-hq/element-web#21016](https://github.com/element-hq/element-web/issues/21016), [element-hq/element-web#24392](https://github.com/element-hq/element-web/issues/24392), [matrix-org/matrix-rust-sdk#2978](https://github.com/matrix-org/matrix-rust-sdk/pull/2978)

### timeline-ordering-gaps-pagination-scroll

Domain report: [failure-modes/timeline-ordering-gaps-pagination-scroll.md](failure-modes/timeline-ordering-gaps-pagination-scroll.md) (1849 matching complaints).

#### C44. Gaps not represented end to end, so blocks of history silently vanish

ARCHITECTURAL. Affected: element-web 2016-2024, hydrogen-web 2021, element-ios 2021, Element X iOS/Android 2023-2025. Roughly 150 related items.

- **Symptom.** Large blocks of messages missing with no spinner and no way to load them; other devices show them; cache appears flushed behind gaps.
- **Root cause.** Storage knew the gap but a higher layer flattened it: Rust Timeline 'has no way to represent gaps, gaps are removed' (rust-sdk#4632); Hydrogen viewport fill skipped gaps (hydrogen-web#224); proxy burst loss (sliding-sync#56); gaps block cached content (element-x-ios#3872).
- **Triggers.** Limited syncs after backgrounding, chunked cache lazy-loading, notification opens, burst sends across reconnect.
- **What was tried.** Rust timeline made to lazy-load chunk by chunk so gaps become pagination boundaries (2025). Each new layer reintroduced it: web 2016, hydrogen 2021, EX 2023 and 2025.
- **Fabric invariant.** A gap is a first-class item in every layer to the view model; no layer emits a contiguous sequence spanning a gap; cached events beyond a gap display immediately with a gap row.
- **Regression test.** nio E1..E50 read; offline; E51..E150; limited sync gives E141..E150; cold restart; view = [E1..E50, Gap, E141..E150]; scrolling loads exactly E51..E140 in order.
- **Evidence.** [matrix-org/matrix-rust-sdk#4632](https://github.com/matrix-org/matrix-rust-sdk/pull/4632), [element-hq/element-x-ios#3773](https://github.com/element-hq/element-x-ios/issues/3773), [element-hq/element-x-ios#1787](https://github.com/element-hq/element-x-ios/issues/1787), [element-hq/hydrogen-web#224](https://github.com/element-hq/hydrogen-web/issues/224)

#### C45. Overlapping results spliced in the wrong place: mangled order

ARCHITECTURAL. Affected: element-web/matrix-js-sdk 2017-2019, hydrogen-web 2020, element-android 2022, matrix-rust-sdk/Element X 2025-2026. Roughly 60 related items.

- **Symptom.** History in out-of-order blocks, today's messages before last week's, 'live timeline 0 is no longer live' freezes, scroll-jump loops.
- **Root cause.** Merge kept duplicates in old positions and inserted only new events at the gap ([D,E,F] + [A..F] -> DEFABC, rust-sdk#4748); js-sdk linked-timelines splicing broke liveness (element-web#8593, js-sdk#873); index-based change sets diverged (element-android#5528); order tracker drift panics (rust-sdk#5416); uniqueness only enforced in Aug 2026 (rust-sdk#6872).
- **Triggers.** Back-pagination reaching sync-received events, empty sync batches with new prev_batch, repeated limited syncs, cache reloads.
- **What was tried.** Dedup-and-reinsert fix (2025), cross-store uniqueness invariants (2026); js-sdk refused bad splices rather than changing model. 2017-2019, 2020, 2022, 2025-2026.
- **Fabric invariant.** Each event ID at most once per room store and each slot one event (DB constraints + tests); merging removes overlapping events and reinserts the batch in server order at the gap it fills.
- **Regression test.** Scripted: sync [D,E,F]; sync [] prev_batch PB1; /messages from PB1 returns [A..F]; stored order A..F. Property test of random overlapping batches vs model.
- **Evidence.** [matrix-org/matrix-rust-sdk#4748](https://github.com/matrix-org/matrix-rust-sdk/pull/4748), [matrix-org/matrix-rust-sdk#4746](https://github.com/matrix-org/matrix-rust-sdk/issues/4746), [element-hq/element-x-ios#3769](https://github.com/element-hq/element-x-ios/issues/3769), [element-hq/element-x-android#4425](https://github.com/element-hq/element-x-android/issues/4425)

### server-misbehaviour-and-client-resilience

Domain report: [failure-modes/server-misbehaviour-and-client-resilience.md](failure-modes/server-misbehaviour-and-client-resilience.md) (17742 matching complaints).

#### C46. Spec-optional fields treated as required; Synapse quirks treated as spec

ARCHITECTURAL. Affected: element-android 2021-2022, element-web 2020-2024, element-ios 2022, Element X iOS 2023. Roughly 150 related items.

- **Symptom.** On Conduit/conduwuit/Dendrite: infinite repeated timeline, no OTKs uploaded (all UTD), search crash, missing profiles when scrolling, stale members causing UTDs, null-list crashes, R crypto unable to send, threads not updating or reversed.
- **Root cause.** Development against Synapse only: relied on /messages end always present (element-android#5168), OTK count section always present (element-android#3725), arrays never null (element-android#2665), redundant members (element-web#21034), LL disabled on gappy syncs (element-web#27285), txnId reuse accepted (element-android#3589), /relations order (element-web#27664).
- **Triggers.** Any non-Synapse server, Synapse changes, empty results.
- **What was tried.** One patch per field; multi-server test matrix requested 2022 (element-android#5496), Dendrite runs added 2025. Continuous 2020-2024; directly relevant to tuwunel.
- **Fabric invariant.** Response models generated from spec OpenAPI: non-required fields optional, absent collections empty, absent counters per spec semantics, null accepted; optional server behaviour requested explicitly.
- **Regression test.** Run full suite against tuwunel and against a 'spec-minimum' proxy profile that strips optional fields, converts empty arrays to absent, omits end at room start and zero OTK counts.
- **Evidence.** [element-hq/element-android#5168](https://github.com/element-hq/element-android/pull/5168), [element-hq/element-android#3725](https://github.com/element-hq/element-android/issues/3725), [element-hq/element-web#15484](https://github.com/element-hq/element-web/issues/15484), [element-hq/element-android#2665](https://github.com/element-hq/element-android/pull/2665)

#### C47. One malformed item poisons sync, a room or the store (strict decoding)

ARCHITECTURAL. Affected: matrix-rust-sdk/Element X 2023-2026, sliding-sync proxy 2023, element-web 2025, hydrogen-web 2020. Roughly 120 related items.

- **Symptom.** Element X never syncs again after an invalid mxid; busy loop on a 255+ byte ID; whole timeline block dropped; entire room crashes on one invalid event; stored state returns wrong event types; DM list wiped.
- **Root cause.** Whole-response strong typing: any element failing validation fails the response (element-x-ios#761, rust-sdk#1973); filter_map+zip misaligned events and corrupted the DB (rust-sdk#2244); ignoring undecodable state events diverged from server state (rust-sdk#6055); proxy cascade failures (sliding-sync#223).
- **Triggers.** Federation from weakly validating servers, bridges, old room versions, crafted spam IDs, other clients' malformed account data.
- **What was tried.** Patched per field for three years; 2026 state-event fix finally deserializes type/state_key first and always updates the state map. 2020 (hydrogen), 2023, 2025, 2026.
- **Fabric invariant.** Two-level decoding: lenient envelope with per-element isolation; each element kept as raw JSON plus on-demand typed view; decode failure is a stored inert value, never fails the batch; invalid state content updates the state map as 'absent' per spec.
- **Regression test.** Proxy injects into live sync: 300-byte mxid in device_lists, event without type, power_levels with users:'nope', numeric body, invalid m.direct key, malformed receipt; sync continues, all other events stored, invalid key preserved on Fabric's next m.direct write.
- **Evidence.** [element-hq/element-x-ios#761](https://github.com/element-hq/element-x-ios/issues/761), [matrix-org/matrix-rust-sdk#1973](https://github.com/matrix-org/matrix-rust-sdk/issues/1973), [matrix-org/matrix-rust-sdk#2244](https://github.com/matrix-org/matrix-rust-sdk/pull/2244), [matrix-org/matrix-rust-sdk#6055](https://github.com/matrix-org/matrix-rust-sdk/pull/6055)

#### C48. Authentication edge cases surfacing from the server

ARCHITECTURAL. Affected: Element X Android 2023, element-web 2022/2026, synapse 2025. Roughly 100 related items.

- **Symptom.** Random OIDC logouts, session-restore loops, 401 on /sync after idle, soft logout after refresh, all clients locked out after a server upgrade.
- **Root cause.** Refresh races and introspection failures indistinguishable from revocation (element-x-android#1153, synapse#18659), no pre-expiry refresh (element-web#33039), refresh where rotated token could not persist (element-web#21098).
- **Triggers.** Concurrent requests during refresh, multiple processes sharing tokens (app+agent), server upgrades, clock skew.
- **What was tried.** Per-client refresh fixes; auth report covers depth. 2022 to 2026.
- **Fabric invariant.** One single-flight token refresher under the sync-ownership lock; rotated refresh token persisted before use of new access token; soft_logout/network/5xx failures retried without wiping data; only confirmed invalid_grant logs out, keeping the store.
- **Regression test.** Short token lifetime; app+agent through 20 refresh cycles with injected 503 and dropped refresh response: no logout, no double refresh, sync continues.
- **Evidence.** [element-hq/element-x-android#1153](https://github.com/element-hq/element-x-android/issues/1153), [element-hq/element-web#33039](https://github.com/element-hq/element-web/issues/33039), [element-hq/element-web#21098](https://github.com/element-hq/element-web/issues/21098), [element-hq/synapse#18659](https://github.com/element-hq/synapse/issues/18659)

#### C49. Server state resets and rollbacks

ARCHITECTURAL. Affected: synapse 2016-2026, sliding-sync proxy 2024, element-web 2019-2022, element-android 2022. Roughly 35 related items.

- **Symptom.** Rooms vanish or reappear, 1,500 members gone, old join rules/power levels, zombie names, encryption apparently disabled; proxy cannot recover even after initial sync.
- **Root cause.** Server recomputes old state (state-res bugs, missing auth events, unknown prev_events) and sends it as new (synapse#16825, #14481, #19970); clients cannot tell; proxy ignored later correct state as 'already seen' (sliding-sync#412); $LAZY misses reverted membership (synapse#18782); redacted m.room.encryption treated as unencrypted (element-meta#1501).
- **Triggers.** Buggy/malicious federation, netsplits, room upgrades, conduwuit-family storage bugs.
- **What was tried.** Synapse state-res fixes over years; Element Android 'once encrypted always encrypted' guard (element-android#5136). v1, v2, v10 rooms; still 2026.
- **Fabric invariant.** Security-relevant room properties monotonic (never send plaintext once encrypted); latest authoritative state replaces local state wholesale so recovery is automatic; anomaly-triggered full /state refresh.
- **Regression test.** Proxy delivers older state_after without m.room.encryption and older power levels: Fabric keeps encrypting, warns, later correct state restores; own membership leave without timeline event triggers /state verification before removal.
- **Evidence.** [element-hq/synapse#16825](https://github.com/element-hq/synapse/issues/16825), [element-hq/synapse#14481](https://github.com/element-hq/synapse/issues/14481), [element-hq/synapse#19970](https://github.com/element-hq/synapse/issues/19970), [matrix-org/sliding-sync#412](https://github.com/matrix-org/sliding-sync/issues/412)

#### C50. Writes not immediately visible: read-after-write inconsistency

ARCHITECTURAL. Affected: element-web 2016-2023, Element X 2023, synapse ongoing. Roughly 30 related items.

- **Symptom.** First message in a new DM fails or is keyed only to own device; send breaks after join from peek; verification fails without existing DM; settings appear to revert.
- **Root cause.** Assumed write effects already in sync; Synapse lacks read-after-write between workers (synapse#14211); clients acted on stale membership (element-x-ios#1275, element-web#937); no local echo for state (element-meta#1232) and sync overwrote in-progress edits (element-web#6019).
- **Triggers.** Create-then-send, join-then-send, settings edits, worker deployments, slow sync.
- **What was tried.** rust-sdk#868 added wait-until-synced mechanism (2022). 2016 to 2023.
- **Fabric invariant.** Mutations return a handle resolving when the effect is observed in the store; dependent operations await it; state changes have pending local echoes reconciled without clobbering edits.
- **Regression test.** Proxy delays sync 3 s after createRoom/join; immediate encrypted sends decrypt for nio, never encrypted for an incomplete set; topic edit shows pending new value.
- **Evidence.** [element-hq/synapse#14211](https://github.com/element-hq/synapse/issues/14211), [element-hq/element-x-ios#1275](https://github.com/element-hq/element-x-ios/issues/1275), [element-hq/element-web#937](https://github.com/element-hq/element-web/issues/937), [matrix-org/matrix-rust-sdk#868](https://github.com/matrix-org/matrix-rust-sdk/pull/868)

### networking-offline-reconnect-rate-limits

Domain report: [failure-modes/networking-offline-reconnect-rate-limits.md](failure-modes/networking-offline-reconnect-rate-limits.md) (2484 matching complaints).

#### C51. Retry policy missing for must-succeed work, or tight loops for never-succeed work

ARCHITECTURAL. Affected: riot-android 2017, element-web 2018-2025, element-android 2022, rust-sdk 2024. Roughly 200 related items.

- **Symptom.** To-device sends that got a 500 were never retried, wedging Olm. OTK claims abandoned after 10 s, permanently breaking E2EE to whole servers. Joins abandoned. Conversely 100% CPU looping on /keys/query for dead users after a server change. 60 req/s keys/query. A 3pid invite hammered ignoring retry_after_ms 255839.
- **Root cause.** Each feature chose its own retry behaviour. No durable queue with idempotency, backoff and circuit breakers. Feedback loops where response handling re-triggered the same request.
- **Triggers.** Federation latency, remote outages, server response-shape changes, identity churn
- **What was tried.** Persistent to-device queue on web (2022-2023, cross-platform epic). Server fix for failures. Loop suppression in rust-sdk. 2017-2025
- **Fabric invariant.** A persisted OutboundQueue for all non-sync operations, with txnId idempotency, per-operation policies, circuit breakers per server or user, rate-bounded background maintenance, and no re-issue when a response changes nothing.
- **Regression test.** sendToDevice 500 x3: retried with the same txnId and the key delivered once. keys/claim delayed 30 s: nio decrypts. 10 minutes idle with a dead user: at most 2 keys/query for them.
- **Evidence.** [element-hq/element-web#12851](https://github.com/element-hq/element-web/issues/12851), [element-hq/element-meta#673](https://github.com/element-hq/element-meta/issues/673), [element-hq/element-web#24138](https://github.com/element-hq/element-web/issues/24138), [element-hq/element-web#27867](https://github.com/element-hq/element-web/issues/27867)

#### C52. The sync loop silently stalls or dies

ARCHITECTURAL. Affected: riot-web 2015 to Element X 2025, js-sdk 2018, hydrogen 2020, element-ios 2022. Roughly 130 related items.

- **Symptom.** Rooms stop updating with no offline banner and no error. Only a restart helps. Stuck 'syncing' after reopen. Never-ending sync.
- **Root cause.** The js-sdk hung after a 503. Hydrogen halted on 429 or 500. Android got stuck on an HTML 429. Synapse can hold /sync open until the reverse proxy times out (1 h), so clients without their own deadline hang. Element X spun forever on proxy 404s. The SyncService wedged in settingUp. Disk full stopped sync silently. After sleep, stale connections are reused (2015 log: waited 76877501 ms instead of 16000).
- **Triggers.** Sleep/wake, interface change, VPN, 5xx/429, proxy misconfiguration, processing exceptions, disk full
- **What was tried.** Keep-alives, restart on foreground, an offline mode (2025). Backoff still an open issue in 2026. No watchdog. 2015-2025
- **Fabric invariant.** A SyncSupervisor actor gives each request a hard deadline of timeout+15 s. Wake and NWPathMonitor changes cancel and restart the long-poll. Every error is classified and the loop always resumes with capped jittered backoff. lastSuccessfulSyncAt is watched, and the loop restarts with a fault log if stale while the network path is satisfied.
- **Regression test.** A TCP proxy black-holes the long-poll for 10 minutes: Fabric reconnects after timeout+15 s and gets nio's message within 20 s. Simulated wake mid-request: new request within 1 s. A sequence of 503, HTML 429 and malformed JSON: loop continues.
- **Evidence.** [element-hq/element-web#26608](https://github.com/element-hq/element-web/issues/26608), [element-hq/element-x-ios#1388](https://github.com/element-hq/element-x-ios/issues/1388), [element-hq/element-ios#6839](https://github.com/element-hq/element-ios/issues/6839), [matrix-org/matrix-js-sdk#635](https://github.com/matrix-org/matrix-js-sdk/issues/635)

#### C53. Catch-up after sleep or long offline loses or garbles history

ARCHITECTURAL. Affected: element-web 2016-2024, Element X 2023-2026. Roughly 100 related items.

- **Symptom.** Messages missing after unsleep until refresh. About 12 h of history missing everywhere after patchy connectivity. 'Incompatible cache' after sleep. UTDs everywhere after a month offline. Blank screen after a 7-day freeze (M_UNKNOWN_POS). UI freezes or trickles during catch-up.
- **Root cause.** The js-sdk SyncAccumulator ignored limited:true and concatenated across gaps ('I just completely forgot to handle this scenario', element-web#3375). Expired sync positions were not handled. Stale device lists after long gaps. Connection resets lost device-list deltas under SSS.
- **Triggers.** Sleep beyond the timeline limit, long offline, OS freezing the process, server connection expiry
- **What was tried.** Accumulator fix (2017), restart-with-backoff for expired sessions (2026). 2016-2026
- **Fabric invariant.** limited always records a gap with prev_batch and never concatenates. M_UNKNOWN_POS or an invalid since triggers a store-preserving re-sync, keeps the UI, and refreshes device lists. Catch-up is applied in bounded batches with coalesced UI.
- **Regression test.** Block Fabric, nio sends 500 messages, unblock: latest shown, gap marker, pagination fills 500 in order with no duplicates. A proxy injects M_UNKNOWN_POS or an invalid since: recover without clearing the list. SIGSTOP mid-processing for 2 minutes: consistent state.
- **Evidence.** [element-hq/element-web#3375](https://github.com/element-hq/element-web/issues/3375), [element-hq/element-web#21052](https://github.com/element-hq/element-web/issues/21052), [element-hq/element-web#7905](https://github.com/element-hq/element-web/issues/7905), [element-hq/element-x-ios#1524](https://github.com/element-hq/element-x-ios/issues/1524)

#### C54. Offline send queue loses, duplicates, reorders or mis-reports messages

ARCHITECTURAL. Affected: element-web 2018-2026, element-android 2022-2023, element-ios 2022, Element X 2023-2024, hydrogen 2020. Roughly 80 related items.

- **Symptom.** A message sent while offline silently lost. Unsent messages not persisted. 'Not sent' for delivered messages. Resend order 4,2,3,1. Messages queued during a server outage arrive undecryptable.
- **Root cause.** In-memory or per-view queues, failures not blocking subsequent messages, timeout-after-accept treated as failure without txnId reconciliation, encryption at queue time.
- **Triggers.** Offline, flapping network, server down, app restart
- **What was tried.** Send queue redesign in rust-sdk (2024). Web still Z-Chronic. 2018-2026
- **Fabric invariant.** A per-room serial durable queue persisted before the echo shows. A failed head blocks the rest. One txnId per item. Encrypt at transmit time. Remote-echo matching by transaction_id.
- **Regression test.** Black-hole /send, send 4, restart, unblock: nio gets 1-4 once each, decryptable. Forward /send but drop the response: no duplicate.
- **Evidence.** [element-hq/element-x-ios#1726](https://github.com/element-hq/element-x-ios/issues/1726), [element-hq/element-web#7177](https://github.com/element-hq/element-web/issues/7177), [element-hq/element-web#20042](https://github.com/element-hq/element-web/issues/20042), [element-hq/element-web#18942](https://github.com/element-hq/element-web/issues/18942)

#### C55. Probes and parallel connections with server-side side effects (two consumers of one device's stream)

ARCHITECTURAL. Affected: element-web 2024, Element X/rust-sdk 2023-2026. Roughly 20 related items.

- **Symptom.** A feature-detection GET to the sliding-sync proxy made it start syncing with the user's token, stealing to-device messages, so UTDs. App and NSE both ran encryption syncs despite a lock. Connection resets lost device-list updates.
- **Root cause.** Side-effecting probes, and no guaranteed single owner of the device's to-device and device-list stream.
- **Triggers.** Startup capability checks, app plus extension or agent concurrency, connection resets
- **What was tried.** OPTIONS probe (react-sdk#12492). Cross-process lock work 2023-2026, including a revert. 2023-2026
- **Fabric invariant.** Exactly one process consumes the device's sync stream (a fenced ownership lease). Capability detection only via /versions, /capabilities and OPTIONS. The new owner resumes from the committed since.
- **Regression test.** 20 app/agent handovers including SIGKILL: never more than one to-device-bearing /sync in flight, and nio room keys arrive exactly once. The non-owner makes no sync calls.
- **Evidence.** [element-hq/element-web#27426](https://github.com/element-hq/element-web/issues/27426), [matrix-org/matrix-react-sdk#12492](https://github.com/matrix-org/matrix-react-sdk/pull/12492), [matrix-org/matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313), [matrix-org/matrix-rust-sdk#2362](https://github.com/matrix-org/matrix-rust-sdk/pull/2362)

### auth-session-login-logout-tokens

Domain report: [failure-modes/auth-session-login-logout-tokens.md](failure-modes/auth-session-login-logout-tokens.md) (1350 matching complaints).

#### C56. Credentials or store keys unreadable or lost in OS secure storage: 'Unable to restore session', spontaneous logout

ARCHITECTURAL. Affected: element-web 2016-2026, element-ios 2017-2021, element-desktop 2023-2026, element-android 2022, Element X Android 2024. Roughly 150 related items.

- **Symptom.** 'Unable to restore session' from a lost pickle key (encrypts the token and the whole crypto DB). Session lost on restart. Keyring backend changes break the app overnight. iOS showed the login screen when launched before protected data was available, and re-login created a new device and lost history.
- **Root cause.** 'Secret store unavailable' (locked keyring, background launch before unlock, backend change) was indistinguishable from 'absent'. Secrets and the data they protect had no consistency check.
- **Triggers.** Launch at login before unlock, keyring lock or switch, OS upgrade, reinstall, app and extension (Fabric: app plus agent) reading the same item
- **What was tried.** Crash-instead-of-login detection on iOS (incomplete), better error messages on desktop. 2016-2026
- **Fabric invariant.** Secrets live in the data-protection keychain under a shared access group with AfterFirstUnlock. Reads return available, unavailable(reason) or absent. Unavailable keeps the session and retries on unlock or wake. Only absent secret plus absent store means logged out. A generation number is mirrored in the DB.
- **Regression test.** Keychain behind a protocol returns errSecInteractionNotAllowed at agent launch: wait and retry, no login, no new device. Delete the keychain item with the DB present: re-login with the same device ID, crypto store kept.
- **Evidence.** [element-hq/element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), [element-hq/element-ios#1643](https://github.com/element-hq/element-ios/issues/1643), [element-hq/element-desktop#2822](https://github.com/element-hq/element-desktop/issues/2822), [element-hq/element-web#32279](https://github.com/element-hq/element-web/issues/32279)

#### C57. Refresh-token rotation races reuse a consumed refresh token, killing the session

ARCHITECTURAL. Affected: Element X Android/iOS 2023-2025, element-web/desktop 2024-2026, MAS 2025-2026. Roughly 80 related items.

- **Symptom.** Random logouts with InvalidGrant or 'Token is not active'. A 401 on /sync after 5 minutes idle. 'Authorization grant already used'. Each logout creates a new device and risks history loss.
- **Root cause.** Rotating refresh tokens are single-use. Two processes (app plus extension) refreshed concurrently, and an idle process never learned of another's refresh (rust-sdk#2418). In-flight requests retried with the old token. Suspension between refresh and use expired the new token, treated as logout. A failed IndexedDB write left a stale token that was preferred on read, then the client wiped all data. MAS compat refresh marked new tokens consumed. Deadlocks in refresh callbacks.
- **Triggers.** App plus agent or extension, multiple tabs or profiles, sleep or hibernation, kill between token receipt and persist, keychain write failure, 5-minute TTLs
- **What was tried.** rust-sdk cross-process lock plus token hash (2023, redesign). js-sdk patched 3 times (2025). Still recurring in 2026. 2023-2026 every few months
- **Fabric invariant.** A single TokenStore with a cross-process mutex allows at most one refresh in flight. Re-read the keychain before refreshing. Persist the new pair durably (keychain confirmed, generation bumped) before using it or releasing the lock. Requests carry the token generation. Proactive re-read and refresh on wake.
- **Regression test.** Mock single-use token endpoint. App and agent hit 401 simultaneously: exactly one refresh, both continue. SIGKILL after token response before the keychain write: no reuse, never wipe. SIGSTOP the agent past TTL right after refresh: it re-reads and continues.
- **Evidence.** [element-hq/element-x-android#1153](https://github.com/element-hq/element-x-android/issues/1153), [matrix-org/matrix-rust-sdk#2418](https://github.com/matrix-org/matrix-rust-sdk/issues/2418), [matrix-org/matrix-rust-sdk#2440](https://github.com/matrix-org/matrix-rust-sdk/pull/2440), [element-hq/element-web#27914](https://github.com/element-hq/element-web/issues/27914)

#### C58. Transient failures treated as authentication failures; startup needs network for OIDC metadata, causing forced logout

ARCHITECTURAL. Affected: element-web/desktop 2016-2026, element-ios 2022, element-android 2022, rust-sdk 2025. Roughly 40 related items.

- **Symptom.** Logged out when launched offline, on a train before WiFi, after hibernation or a VPN switch, or during an auth-server outage. Session destroyed because the server's database was broken.
- **Root cause.** Network errors, timeouts and 5xx from the token endpoint were mapped to refresh failure, then to logout. The OIDC token refresher fetched issuer metadata at construction, so it wasn't created offline and the first expiry logged out. In rust-sdk, /versions needed a token refresh and SyncService construction failed on network errors.
- **Triggers.** Offline launch, captive portal, VPN-only issuer, sleep longer than TTL, server misconfiguration
- **What was tried.** Case-by-case patches (lazy refresher js-sdk#5106, element-web#34918). No classification layer. 2024, 2025 (twice), 2026
- **Fabric invariant.** A session ends only on a definitive statement (M_UNKNOWN_TOKEN soft_logout:false after a successful re-read and refresh attempt, or invalid_grant), and then goes to soft logout. Transport, 5xx, HTML and metadata failures keep the session. Issuer metadata is persisted. No blocking network I/O at startup.
- **Regression test.** Quit, wait past TTL, launch with the proxy refusing connections: cached UI, session kept, then one refresh and the same device on reconnect. Token endpoint 503, HTML 502 and reset: never logout. soft_logout:true: soft-logout UI with data kept.
- **Evidence.** [element-hq/element-web#34834](https://github.com/element-hq/element-web/issues/34834), [element-hq/element-web#31229](https://github.com/element-hq/element-web/issues/31229), [matrix-org/matrix-js-sdk#5106](https://github.com/matrix-org/matrix-js-sdk/pull/5106), [element-hq/element-desktop#2739](https://github.com/element-hq/element-desktop/issues/2739)

#### C59. Destructive auto-recovery wipes local data and keys on auth or storage errors

ARCHITECTURAL. Affected: element-web 2016-2026, matrix-ios-sdk 2022. Roughly 30 related items.

- **Symptom.** The client 'deletes all local data and forces re-login with a new device ID'. Session destroyed by a server outage. Offered to delete encrypted messages after an upgrade. A dismissed modal destroyed the session. The background store cleared the main store.
- **Root cause.** Wipe and restart was the default recovery because there was no per-component repair.
- **Triggers.** Token errors, server failures, version skew, missing tokens, modal dismissal
- **What was tried.** Individual patches. The policy persists. 2016-2026
- **Fabric invariant.** Never delete the crypto store, keys, tokens or cache automatically. Degraded states offer repair. Deletion needs explicit typed confirmation after a backup or export check and never fires on dismissal. Soft logout preserves everything.
- **Regression test.** Inject invalid_grant, M_UNKNOWN_TOKEN soft_logout:false, newer schema, unavailable keychain, and all-500. The crypto DB and key are byte-identical and the device ID unchanged.
- **Evidence.** [element-hq/element-web#34866](https://github.com/element-hq/element-web/issues/34866), [element-hq/element-web#29517](https://github.com/element-hq/element-web/issues/29517), [element-hq/element-web#31607](https://github.com/element-hq/element-web/issues/31607), [element-hq/element-web#35272](https://github.com/element-hq/element-web/issues/35272)

### security-privacy

Domain report: [failure-modes/security-privacy.md](failure-modes/security-privacy.md) (2753 matching complaints).

#### C60. Message authenticity: unauthenticated key sources and unknown senders

ARCHITECTURAL. Affected: All clients; Element Web 2016-2024, matrix-js-sdk, Element X, matrix-rust-sdk. Roughly 60 related items.

- **Symptom.** Backup-decrypted history flagged forever; messages from deleted devices unattributable; 2016 identity keys not bound to Olm senders; unknown key-share attack; keys requested from users whose forwards are rejected.
- **Root cause.** Keys reach devices via paths that do not prove the session creator (backup, forwarding, import); implementations over-trusted or permanently warned and did not record sender device keys (element-web#14323, #2215, #2483, matrix-js-sdk#2982, matrix-rust-sdk#5768).
- **Triggers.** Backup restore, forwarded keys, deleted devices.
- **What was tried.** Forward acceptance restricted (2022); MSC4147 sender_device_keys; MSC4048 pending. Chronic.
- **Fabric invariant.** Every inbound session records provenance (direct(senderDevice), forwardedFromOwnVerifiedDevice, backup, import, historyShare(inviter)) and per-message authenticity derives from it; forwarded keys only from own verified devices answering our requests, history keys only from the inviter per rules; Olm payload sender/recipient keys and IDs checked; MSC4147 sender device keys stored.
- **Regression test.** Another-user driver sends an unsolicited m.forwarded_room_key: ignored, message stays UTD; backup-sourced session marked backup until a direct key connects; message from a later-deleted nio device keeps sender device and keys.
- **Evidence.** [element-hq/element-web#14323](https://github.com/element-hq/element-web/issues/14323), [element-hq/element-meta#2528](https://github.com/element-hq/element-meta/issues/2528), [element-hq/element-web#2215](https://github.com/element-hq/element-web/issues/2215), [element-hq/element-web#2483](https://github.com/element-hq/element-web/issues/2483)

#### C61. Untrusted markup and file names not handled safely

ARCHITECTURAL. Affected: Riot/Element Web 2016-2022, matrix-react-sdk, riot-android, matrix-rust-sdk, Sydent. Roughly 40 related items.

- **Symptom.** Broken topic sanitisation; generated markup shown as raw HTML; regex-based reply stripping; insufficient img sanitisation; path traversal via downloaded file names; HTML injection in Sydent.
- **Root cause.** Multiple ad-hoc escaping paths instead of one parser-based sanitiser (element-web#3461, #23159, matrix-react-sdk#5006, #1244, matrix-rust-sdk#1847); event file names used as paths (riot-android#2019); templates (sydent#152); CSP as backstop (element-web#3632).
- **Triggers.** Malicious formatted_body, topics, file names.
- **What was tried.** Parser-based sanitiser, filename sanitisation. 2016-2022.
- **Fabric invariant.** formatted_body parsed by one tolerant tokenizer into a typed rich-text tree limited to the spec allow-list, never handed to WebKit or NSAttributedString(html:); img only with mxc sources via authenticated media; allow-listed link schemes; reply fallbacks removed structurally; event file names reduced to safe leaf names (no separators, leading dots, control or bidi overrides) and saved via the save panel.
- **Regression test.** Fuzz the tokenizer/sanitiser with XSS/mXSS payloads, nesting bombs and malformed markup: only allow-listed nodes, no crashes, within time budget; nio sends files named '../../.ssh/authorized_keys' and with RTL override: suggested names are safe leaf names.
- **Evidence.** [element-hq/element-web#3461](https://github.com/element-hq/element-web/issues/3461), [element-hq/element-web#23159](https://github.com/element-hq/element-web/issues/23159), [matrix-org/matrix-react-sdk#5006](https://github.com/matrix-org/matrix-react-sdk/pull/5006), [matrix-org/matrix-react-sdk#1244](https://github.com/matrix-org/matrix-react-sdk/pull/1244)

#### C62. Plaintext sent into encrypted rooms when encryption state is unknown or lost

ARCHITECTURAL. Affected: Riot/Element Web 2017-2026, Element iOS 2021-2022, Element Android 2022, matrix-rust-sdk 2023-2024, Element X 2025. Roughly 25 related items.

- **Symptom.** Images or messages sent unencrypted into encrypted rooms; a peer's messages 'suddenly unencrypted'; rooms not recognised as encrypted after losing m.room.encryption; encrypted rooms flashing as unencrypted.
- **Root cause.** Encryption as a boolean derived from local state that could be missing or not yet loaded: Element iOS queried the algorithm before storing it on the image path (element-ios#5567/#5564, #5184); Element Android lost the state event (element-android#5068); Rust is_encrypted buggy and racy (matrix-rust-sdk#2405) and stale after enabling (#3713); js-sdk's sticky protection error swallowed in the UI (element-web#18463).
- **Triggers.** Media send paths, missing state after gappy syncs or server bugs, enabling encryption then sending immediately.
- **What was tried.** Per-platform fixes; tri-state request_encryption_state in Rust. 2017-2025 across all platforms.
- **Fabric invariant.** Room encryption state is an enum (unknown, unencrypted, encrypted(settings)); sends require a known state and unknown triggers a fetch-and-wait; once encrypted it is sticky in the store and later absence produces a warning and blocks plaintext; all content types share one send pipeline and decision.
- **Regression test.** Delete Fabric's stored m.room.encryption via hook (or proxy strips it from sync and /state); send text, image and reaction; every outgoing room event is m.room.encrypted and a warning shows; enable encryption and send within 5 ms: encrypted.
- **Evidence.** [element-hq/element-ios#5564](https://github.com/element-hq/element-ios/issues/5564), [element-hq/element-ios#5567](https://github.com/element-hq/element-ios/pull/5567), [element-hq/element-ios#5184](https://github.com/element-hq/element-ios/issues/5184), [element-hq/element-android#5068](https://github.com/element-hq/element-android/issues/5068)

#### C63. Secrets leak into logs, error messages, URLs and debug output

ARCHITECTURAL. Affected: Riot/Element Web 2017-2023, Element iOS, matrix-rust-sdk, vodozemac, Element Call. Roughly 20 related items.

- **Symptom.** Error dialogs showing access tokens; rageshakes containing decrypted bodies; tokens in Debug output; recovery keys pasted into bug reports; E2EE call passwords in URLs; TURN credentials in plaintext.
- **Root cause.** Access token in URL query strings printed by errors (element-web#5139, #5374, element-ios#2071); logging whole events on errors (element-web#26376); Debug impls including tokens or private keys (matrix-rust-sdk#1137, #1313, vodozemac#184); secrets in URLs (element-call#1325).
- **Triggers.** Error paths, rageshakes, debug logging.
- **What was tried.** Header auth, redacted Debug, rageshake checks (element-meta#2655). 2017-2024.
- **Fabric invariant.** Secret-bearing values are wrapper types whose description/debugDescription/mirror/log encoding redact; tokens only in Authorization headers; user-visible errors built from typed errors, never URLs or raw bodies; Export Logs scans for recovery-key-shaped strings and known secrets.
- **Regression test.** Full session with known secrets and plaintext (login, sync, encrypted send/receive, verification, backup, forced HTTP error); exported OSLogStore logs contain none of them; String(describing:) and dump() of every secret type contain no secret.
- **Evidence.** [element-hq/element-web#5139](https://github.com/element-hq/element-web/issues/5139), [element-hq/element-web#5374](https://github.com/element-hq/element-web/issues/5374), [element-hq/element-ios#2071](https://github.com/element-hq/element-ios/issues/2071), [element-hq/element-web#26376](https://github.com/element-hq/element-web/issues/26376)

#### C64. A malicious or faulty homeserver can weaken E2EE guarantees

ARCHITECTURAL. Affected: All clients; Synapse. Roughly 15 related items.

- **Symptom.** Server-controlled membership and device lists allow device injection or fake invites to obtain keys; servers can hide encryption state; rollback re-issues OTKs; kicked knockers could read history via /messages; private receipts leaked to appservices for four years; room names/topics unencrypted.
- **Root cause.** Clients trusting server assertions about membership, devices and room state (element-x-ios#1496, element-web#18463, element-meta#2155, #2411); server bugs exposing data (synapse#13968, #20114).
- **Triggers.** Malicious or compromised servers, server bugs, DB restores.
- **What was tried.** Cross-signing and identity pinning mitigate; server bugs fixed individually. Systemic.
- **Fabric invariant.** Trust decisions rely on cryptographic identity: non-cross-signed devices of verified users are flagged and, per policy, excluded from sharing; encryption is sticky; invite-time key sharing only to cross-signed devices under history rules; the UI states which metadata is unencrypted.
- **Regression test.** Driver uploads a nio device not signed by nio's self-signing key: Fabric (having verified nio) flags it and withholds keys under the strict policy; proxy strips m.room.encryption from state: Fabric keeps encrypting.
- **Evidence.** [element-hq/element-x-ios#1496](https://github.com/element-hq/element-x-ios/issues/1496), [element-hq/element-web#18463](https://github.com/element-hq/element-web/issues/18463), [element-hq/element-meta#2155](https://github.com/element-hq/element-meta/issues/2155), [element-hq/element-meta#2411](https://github.com/element-hq/element-meta/issues/2411)

#### C65. Hygiene of hand-written crypto code

ARCHITECTURAL. Affected: vodozemac, libolm-based clients, matrix-rust-sdk; directly relevant because Fabric implements Olm/Megolm/SAS/backup crypto in Swift. Roughly 15 related items.

- **Symptom.** Side channel in non-constant-time Base64 decoding of secret keys; all-zero public key accepted; private keys exposed via Debug; libolm PkEncryption compat quirks; unmaintained C library; libolm accepting malformed padding; libolm pickle import key-counter bug.
- **Root cause.** Implementation-level details of crypto primitives and compatibility layers (vodozemac#156, #297, #184, #171, matrix-rust-sdk#3938, element-meta#2338, vodozemac#382).
- **Triggers.** Attacker-controlled inputs, migrations from libolm, logging.
- **What was tried.** Fixed via advisories in vodozemac 2024-2026. Recurring advisories.
- **Fabric invariant.** Secret material decoded and compared in constant time; public keys validated (reject all-zero/low-order Curve25519, wrong lengths); secret types never printable or Codable into logs and zeroised where possible; every primitive and protocol step checked against vodozemac vectors and live interop including vodozemac's strictness choices (padding, MAC truncation, skipped-key limits).
- **Regression test.** Unit: all-zero and low-order keys rejected in X25519/Ed25519 paths; String(describing:) of secret types redacted. Interop: Fabric and vodozemac exchange Olm, Megolm, SAS and backup payloads both ways including malformed inputs and agree on accept/reject for each.
- **Evidence.** [matrix-org/vodozemac#156](https://github.com/matrix-org/vodozemac/pull/156), [matrix-org/vodozemac#297](https://github.com/matrix-org/vodozemac/pull/297), [matrix-org/vodozemac#184](https://github.com/matrix-org/vodozemac/pull/184), [matrix-org/vodozemac#171](https://github.com/matrix-org/vodozemac/pull/171)

#### C66. Local secrets survive logout and uninstall; logout is non-atomic

ARCHITECTURAL. Affected: Element Desktop (Windows) 2025, Element Web/Desktop 2026, Element X iOS. Roughly 10 related items.

- **Symptom.** Reinstalling Element Desktop opens the previous session with full encrypted history; interrupted logouts leave storage half-wiped; logged-out devices stay visible to others.
- **Root cause.** Keychain/Credential Manager entries not purged (element-web#32019); logout ordered destroy-key, network, then wipe with no feedback (element-web#35064); device deletion not completed (element-x-ios#2434).
- **Triggers.** Uninstall/reinstall, slow networks during logout, shared machines.
- **What was tried.** Open. Persistent.
- **Fabric invariant.** Logout is a journaled local operation completing without the network: wipe store, Keychain item, media cache, search index and delivered notifications, then server logout and device deletion retried from the journal; store and credentials are one unit so a reinstall never resumes a session from the Keychain alone.
- **Regression test.** Logout with the proxy blocking the network: local data and Keychain item gone immediately, server logout when the network returns; delete Application Support and relaunch: no session resumed.
- **Evidence.** [element-hq/element-web#32019](https://github.com/element-hq/element-web/issues/32019), [element-hq/element-web#35064](https://github.com/element-hq/element-web/issues/35064), [element-hq/element-x-ios#2434](https://github.com/element-hq/element-x-ios/issues/2434), [element-hq/riot-android#949](https://github.com/element-hq/riot-android/issues/949)

### e2ee-verification-cross-signing

Domain report: [failure-modes/e2ee-verification-cross-signing.md](failure-modes/e2ee-verification-cross-signing.md) (1741 matching complaints).

#### C67. Cross-signing bootstrap and reset are non-atomic and non-resumable

ARCHITECTURAL. Affected: Element Web/Desktop 2020-2026, Element X iOS/Android 2024-2025, MAS-backed servers. Roughly 70 related items.

- **Symptom.** After cancelling, refreshing, a wrong password or closing the OAuth page mid-reset, every verify/reset spins forever or reports mismatched keys; or public keys were never published so nobody can verify the account.
- **Root cause.** Long network sequences run as one in-memory promise chain with destructive steps first: aborting left 4S and cross-signing mismatched (element-web#13338, 2020); publish failure never retried while private keys were stored in 4S (element-web#27253, #27252); an interrupted reset wiped 4S account data before uploading, and the next resetEncryption() deadlocked on empty data with no error handling (element-web#34642, matrix-js-sdk#5474, 2026); Element X endless spinners on reset and wrong UIA password (element-x-android#3316, #4280, element-x-ios#3718).
- **Triggers.** UIA/OAuth interruption, wrong password, refresh or crash mid-flow, network errors, accounts with partial state.
- **What was tried.** Each stuck path patched after reports. Same shape in 2020 and 2026.
- **Fabric invariant.** Bootstrap/reset is a persisted, resumable state machine committing its step before each network action; idempotent steps ordered so nothing is destroyed until the replacement is generated, sealed locally, uploaded and confirmed by read-back; UIA/OAuth steps have cancellation and timeouts returning to consistent states; publish failures retried until success; never store private cross-signing keys in 4S that differ from the published ones.
- **Regression test.** For each step boundary k of reset: kill Fabric (or cancel UIA) at k, relaunch, assert convergence: published master key equals 4S copy, default 4S key decrypts all secrets, backup signed by master key, confirmed by an independent vodozemac-based Python checker; wrong UIA password re-prompts without partial state.
- **Evidence.** [element-hq/element-web#13338](https://github.com/element-hq/element-web/issues/13338), [element-hq/element-web#27253](https://github.com/element-hq/element-web/issues/27253), [element-hq/element-web#27252](https://github.com/element-hq/element-web/issues/27252), [element-hq/element-web#34642](https://github.com/element-hq/element-web/issues/34642)

#### C68. Verification reports success but the device stays unverified

ARCHITECTURAL. Affected: Element Web/Desktop (legacy 2020-2021, Rust 2024-2026), Element iOS, Element X Android; all servers. Roughly 60 related items.

- **Symptom.** Both sides show the green verified screen after emoji/QR, yet the device keeps asking to be verified and its messages carry 'not verified by its owner'; repeating never sticks.
- **Root cause.** Success declared after the SAS/QR exchange while signature upload and secret transfer were best-effort: an outgoing secret-request insert hit an IndexedDB ConstraintError on a stale row and, sharing a transaction with verification state, failed both permanently (element-web#27805 in 2024, again #33066/matrix-rust-sdk#6518, fixed by upsert matrix-rust-sdk#6631 in 2026); verifying against devices lacking secrets 'succeeds' but transfers nothing (element-meta#2642, element-web#17218); signature uploads rejected (element-web#12790, #26011) and retry did nothing (#13287).
- **Triggers.** Verifying with legacy/third-party clients or devices missing secrets, flaky networks after the exchange, server rejections, leftover state from failed attempts.
- **What was tried.** Store bug fixed after two years; mitigation layers in element-meta#2642; core coupling unchanged. 2020, 2024, 2026 with many duplicates.
- **Fabric invariant.** A flow's terminal state reflects outcome: 'verified' only after the uploaded signature is visible in a subsequent /keys/query and, for self-verification, received secrets validate against the published public keys; intermediate states time out into typed failures; secret requests are idempotent upserts and never share a failure domain with verification state; devices lacking the self-signing key never act as verifiers; signature uploads and secret requests are durable retried jobs.
- **Regression test.** Two Fabric devices plus a vodozemac-based Python driver as third-party verifier: driver sends no secrets, B ends in secretsNotReceived and then verifies successfully against Fabric A; proxy drops the /keys/signatures/upload response once, retry ends verified per /keys/query; proxy returns M_INVALID_SIGNATURE, typed failure shown.
- **Evidence.** [element-hq/element-web#33066](https://github.com/element-hq/element-web/issues/33066), [matrix-org/matrix-rust-sdk#6518](https://github.com/matrix-org/matrix-rust-sdk/issues/6518), [matrix-org/matrix-rust-sdk#6631](https://github.com/matrix-org/matrix-rust-sdk/pull/6631), [element-hq/element-web#27805](https://github.com/element-hq/element-web/issues/27805)

#### C69. Unverified-device policy breaks or silently drops sends

ARCHITECTURAL. Affected: Element X iOS/Android 2024-2026, Element Web 2019. Roughly 15 related items.

- **Symptom.** Messages refuse to send with no explanation or retry in rooms where a verified user has an unverified device; the first of two quick messages vanishes; stuck sends invisible in the room list; calls fail silently.
- **Root cause.** Trust policy evaluated inside the send path with an error outcome rather than a stored state: generic failure without resend (element-x-ios#3287), race losing the first message (#3473), invisible failures (#4048, #4815, element-x-android#7106); earlier 'send anyway' ignored the room setting (element-web#9235).
- **Triggers.** Verified contacts adding unverified devices, identity changes, fast successive sends.
- **What was tried.** UI and retry affordances added after reports. Appeared as soon as invisible-crypto policies made trust blocking (2024-2026).
- **Fabric invariant.** Policy evaluation yields a typed outcome stored on the queued event (ok, withheldFrom(devices), blocked(reason, users)); blocked events stay in the ordered per-room queue with actions and are never dropped; followers wait in order; queue state visible in the room list.
- **Regression test.** Python driver gives nio a verified identity in Fabric's view then adds an unverified nio device; Fabric sends two messages 5 ms apart; both queued as blocked with the right users, room list shows unsent; after resolving, both delivered in order and decrypt.
- **Evidence.** [element-hq/element-x-ios#3287](https://github.com/element-hq/element-x-ios/issues/3287), [element-hq/element-x-ios#3473](https://github.com/element-hq/element-x-ios/issues/3473), [element-hq/element-x-ios#4048](https://github.com/element-hq/element-x-ios/issues/4048), [element-hq/element-x-ios#4815](https://github.com/element-hq/element-x-ios/issues/4815)

#### C70. Security properties of verification and key acceptance

ARCHITECTURAL. Affected: Element Web (2016-2023), matrix-js-sdk, Element X iOS. Roughly 10 related items.

- **Symptom.** Two fresh unverified devices offered to cross-sign each other without user input; identity keys not bound to Olm senders (2016); unknown key-share attack; keys requested from other users though rejected; legitimate history keys rejected as unrequested.
- **Root cause.** Trust decisions spread across code paths without a single policy; key acceptance rules implicit (element-web#25720, #2215, #2483, matrix-js-sdk#2982, element-x-ios#1842).
- **Triggers.** Concurrent logins, malicious peers, forwarded keys.
- **What was tried.** Protocol and SDK fixes over time; parts handled via private advisories. Rare but recurring.
- **Fabric invariant.** SAS MACs cover exact key IDs and keys and a key is verified only if it equals the server-published key; secrets sent only to own devices cross-signed by the current self-signing key after explicit requests; forwarded keys only from own verified devices answering our requests and history bundles only from the inviter per rules; an unverified own device cannot verify another.
- **Regression test.** Python driver crafts SAS with mismatched key ID and with a key differing from the published one: Fabric cancels with m.key_mismatch; unsolicited m.forwarded_room_key from another user ignored; two fresh Fabric devices cannot verify each other.
- **Evidence.** [element-hq/element-web#25720](https://github.com/element-hq/element-web/issues/25720), [element-hq/element-web#2215](https://github.com/element-hq/element-web/issues/2215), [element-hq/element-web#2483](https://github.com/element-hq/element-web/issues/2483), [matrix-org/matrix-js-sdk#2982](https://github.com/matrix-org/matrix-js-sdk/pull/2982)

### e2ee-key-backup-recovery-secret-storage

Domain report: [failure-modes/e2ee-key-backup-recovery-secret-storage.md](failure-modes/e2ee-key-backup-recovery-secret-storage.md) (1300 matching complaints).

#### C71. Secret storage and backup configuration drift out of sync

ARCHITECTURAL. Affected: Element Web/Desktop 2020-2026, Element X iOS, Element Android. Roughly 120 related items.

- **Symptom.** Correct passphrase verifies but a second prompt appears for backup; 'Verify with recovery key' does nothing; 'Key storage out of sync' on every launch or offers to create a new key after entering the correct one; recovery key changed without the backup key, losing the backup.
- **Root cause.** Configuration spread across default key, key descriptions, per-secret encryption, backup version and published keys, mutated piecemeal: reset made a new default key without re-encrypting cross-signing secrets (element-web#22727), created 4S without cross-signing keys (#27806), deleted backups without checks (#27841); secrets under a non-default key made dialogs silent no-ops (#29553); out-of-sync detector diverged from repair (#29164, #31793, #29170).
- **Triggers.** Resets from settings, multiple clients editing the account, unverified devices performing resets, partial failures.
- **What was tried.** Buttons removed, detectors tuned, flows rewritten 2024-2025. New variants still in 2026.
- **Fabric invariant.** Account crypto configuration is one typed aggregate evaluated by one pure function into a verdict enum (consistent, secretEncryptedWithNonDefaultKey, crossSigningMissingFromSecretStorage, backupKeyMismatchesBackupVersion, publicKeysNotPublished, privateKeysMismatchPublished, ...); the UI projects the verdict, each verdict has one repair, recomputed after repair; never change the default key without re-encrypting all held secrets; never write 4S lacking cross-signing secrets; never delete a usable backup.
- **Regression test.** Python driver puts a tuwunel account into each inconsistent configuration; Fabric reports the expected verdict, repairs, and an independent checker confirms consistency (default key decrypts every secret, backup key matches version, private keys match published).
- **Evidence.** [element-hq/element-web#22727](https://github.com/element-hq/element-web/issues/22727), [element-hq/element-web#27806](https://github.com/element-hq/element-web/issues/27806), [element-hq/element-web#27841](https://github.com/element-hq/element-web/issues/27841), [element-hq/element-web#29553](https://github.com/element-hq/element-web/issues/29553)

#### C72. Backup work blocks or freezes the app on large accounts

ARCHITECTURAL. Affected: Element Web/Desktop 2018-2024, Element X iOS 2023, Element Android. Roughly 40 related items.

- **Symptom.** 10 s freezes every few seconds while uploading; messages unsent for minutes after a reset or a 420k-key import; 300 MB import never finishes then OOMs on every launch; export fails; 3 hours to restore 124 MB; the same 100 keys re-uploaded repeatedly.
- **Root cause.** Per-session needs_backup boolean meant a reset rewrote every row in one huge transaction locking the store and, via save_changes_lock, sync and sending, and was not resumed after refresh (element-web#26892); batch computation on the UI thread (#26488); backed-up mark not committed (#26782); import logged the entire key map and held everything in memory (element-desktop#1394); export in one transaction (matrix-rust-sdk#2914); per-key writes in legacy restore (element-web#19778).
- **Triggers.** Large accounts (100k-400k sessions), resets, imports.
- **What was tried.** Batching and blocking fixes in 2024; the reset blocking issue remains open. 2018-2024.
- **Fabric invariant.** Each session stores backedUpInVersion: BackupVersion?; a version change is an O(1) metadata write with no bulk row rewrites; uploads/downloads/imports/exports run as background chunked jobs under a per-transaction time budget with persisted progress and cancellation, never holding the writer across network I/O and yielding to sends; logs carry counts only; streaming bounded memory.
- **Regression test.** Release benchmark with 400,000 sessions: local reset under 100 ms; during upload to tuwunel, p95 send latency within budget; 300 MB import under an RSS ceiling; kill at 50% upload and resume without re-uploading committed batches.
- **Evidence.** [element-hq/element-web#26892](https://github.com/element-hq/element-web/issues/26892), [element-hq/element-web#26488](https://github.com/element-hq/element-web/issues/26488), [element-hq/element-web#26782](https://github.com/element-hq/element-web/issues/26782), [element-hq/element-web#26783](https://github.com/element-hq/element-web/issues/26783)

#### C73. Backups created, replaced or deleted unexpectedly, losing history

ARCHITECTURAL. Affected: Element Web 2023-2024, matrix-js-sdk, Element Android. Roughly 20 related items.

- **Symptom.** A fresh login verified with the passphrase created a new backup, losing history if no other session was online; deleted backup still reported; reset uploaded only the subset of keys a device held.
- **Root cause.** Backup version creation reachable from login/verification/reset paths (element-web#26814, release blocker); cached backup state diverged (matrix-js-sdk#4534); resets without checks (element-web#27841); on-demand-only download means devices hold partial key sets (element-meta#2446); legacy-store keys missing (element-android#8814).
- **Triggers.** Fresh logins, resets, migrations.
- **What was tried.** Regression fixed; full-download plan still open. 2023-2024.
- **Fabric invariant.** New backup versions only by explicit user action after confirming server state in the same operation, never from login or verification; before replacing a usable backup, complete a full download or show the count of keys at risk and require confirmation; M_WRONG_ROOM_KEYS_VERSION means re-read, never create; cached state replaced atomically.
- **Regression test.** Two Fabric devices enable backup simultaneously: exactly one version; fresh login verified by recovery key makes no POST /room_keys/version; proxy returns M_WRONG_ROOM_KEYS_VERSION once and no version is created; reset with 1,000 server keys and 10 local runs the full download first.
- **Evidence.** [element-hq/element-web#26814](https://github.com/element-hq/element-web/issues/26814), [matrix-org/matrix-js-sdk#4534](https://github.com/matrix-org/matrix-js-sdk/issues/4534), [element-hq/element-web#27841](https://github.com/element-hq/element-web/issues/27841), [element-hq/element-meta#2446](https://github.com/element-hq/element-meta/issues/2446)

### performance-latency-cpu

Domain report: [failure-modes/performance-latency-cpu.md](failure-modes/performance-latency-cpu.md) (3642 matching complaints).

#### C74. PERF-02 Decryption storms: decrypting everything, on the wrong thread, with per-event store I/O and retry loops

ARCHITECTURAL. Affected: Element Web legacy crypto 2017-2023, Element R 2023-2024, Element iOS 2021-2022, Element Android 2020, hydrogen 2021, rust-sdk 2023-2025. Roughly 120 related items.

- **Symptom.** Minutes of frozen UI after login or launch; history takes 15 minutes to decrypt; the user cannot type the recovery passphrase; sync appears hung with many UTDs.
- **Root cause.** Eager decryption of every initial-sync event to compute notifications and previews (2,179 to 4,643 decryptions), per-event store fetch of the inbound session (30 ms vs 0.1 ms crypto), retries via scans or detached tasks, to-device processed after room events, backup bookkeeping decrypting all sessions.
- **Triggers.** New device login on big accounts, key backup restore, rooms with many UTDs, long offline periods, large to-device backlogs.
- **What was tried.** Per-client patches: skip events older than read receipt (element-ios#4307), Realm upgrade (#6239), mark_inbound_group_sessions_as_backed_up (rust-sdk#2934), long-lived retry task (rust-sdk#4715), hydrogen reorder (#247). Returned with every crypto stack: legacy JS 2020 (#13266), Element R 2023 (#26311, #32131), iOS 2022 (#6240).
- **Fabric invariant.** Within a batch, to-device and room keys are applied before room events are decrypted; decryption runs off-main with an inbound-session LRU; eager decryption limited to notify-candidates newer than the read receipt and each room's latest displayable event; late keys trigger decryption via a session-id index, never scans or polling.
- **Regression test.** nio sends 5,000 encrypted messages over 100 rooms; fresh login then backup import; assert main-thread intervals < 16 ms, decrypt calls before first frame bounded, only affected sessions decrypted after import, composer latency < 50 ms.
- **Evidence.** [element-hq/element-web#13266](https://github.com/element-hq/element-web/issues/13266), [element-hq/element-web#32131](https://github.com/element-hq/element-web/issues/32131), [element-hq/element-ios#4307](https://github.com/element-hq/element-ios/issues/4307), [element-hq/element-ios#6239](https://github.com/element-hq/element-ios/issues/6239)

#### C75. PERF-03 Request storms and feedback loops burn CPU, battery and server

ARCHITECTURAL. Affected: All clients and both SDK generations, 2015-2026. Roughly 60 related items.

- **Symptom.** 100% CPU while idle, fans and battery drain, tens of thousands of requests after restart, hundreds of /event requests blocking startup, millions of key requests, thumbnails retried every 2 s, offline pagination tight loops.
- **Root cause.** Observers emit on no-op changes and their listeners re-trigger the request; failures never negatively cached (dead users re-queried every sync when Synapse dropped the failures field); no single-flight dedup; unbounded fan-out; loops not gated on connectivity.
- **Triggers.** Dead federated servers in device lists, server regressions in error fields, restarts, multiple listeners on one entity, offline mode, multi-device presence.
- **What was tried.** Local fixes per storm: rust-sdk#3442 (no-op emits), UI workaround matrix-react-sdk#12550, synapse#17499 restoring failures, presence rate limiting synapse#18000. 2015 offline loop (#424), 2017 key download explosion (#3588), 2020 sync loop (element-android#2163), 2023 relations storm (#25395), 2024 keys/query loops (#27165, #27867), 2025 (element-x-ios#4102, #3839).
- **Fabric invariant.** All outbound requests pass one coordinator with per-key single-flight, per-class concurrency and rate budgets, negative caching with exponential backoff (including per-remote-server failures), suspension while offline; observable state publishes only on change.
- **Regression test.** Counting proxy: idle 10 min shows only /sync long-polls; unreachable remote user in an encrypted room yields bounded /keys/query per hour; 500 on a thumbnail yields at most 5 attempts per hour; offline scroll issues zero /messages.
- **Evidence.** [element-hq/element-web#27165](https://github.com/element-hq/element-web/issues/27165), [matrix-org/matrix-rust-sdk#3442](https://github.com/matrix-org/matrix-rust-sdk/pull/3442), [element-hq/element-web#27867](https://github.com/element-hq/element-web/issues/27867), [element-hq/element-web#25395](https://github.com/element-hq/element-web/issues/25395)

#### C76. PERF-01 Whole-state snapshot persistence freezes the UI and spikes memory (stop-the-world saves)

ARCHITECTURAL. Affected: Element Web/Desktop and all matrix-js-sdk users 2017-2026; analogous MXFileStore (iOS) and Realm (Android) designs. Roughly 35 related items.

- **Symptom.** UI locks 200 ms to 7 s on each persist; renderer OOMs overnight during overlapping saves; startup replays a giant saved sync for 30-35 s.
- **Root cause.** matrix-js-sdk persists one merged /sync blob for the whole account every few minutes; serialisation runs on the main thread, persists can overlap, and nothing is evicted; startup deserialises and replays the whole blob.
- **Triggers.** Large accounts, long uptime, laptop dark-wake firing timers, slow disks.
- **What was tried.** Patches only: worker offload (js-sdk#412), in-flight flags (#2392, #2569), Promise.all at startup (#5095). Split-per-room proposals open since 2020 (element-web#13243) and 2026 (#31886). 2017 (#3252, #3538), 2022 (element-desktop#680), 2025 (js-sdk#4961, #5095), 2026 still open.
- **Fabric invariant.** Each sync batch is persisted in one SQLite transaction sized to the batch, on the store actor, never the main actor; no code path serialises or loads O(account) data; raw event JSON stored as received.
- **Regression test.** Seed 1,000 rooms on tuwunel; nio sends 500 events across 50 rooms; assert no main-thread signpost interval > 16 ms, store bytes written within 3x raw event bytes, and restart reads only visible rooms' rows.
- **Evidence.** [element-hq/element-web#3252](https://github.com/element-hq/element-web/issues/3252), [element-hq/element-web#3538](https://github.com/element-hq/element-web/issues/3538), [matrix-org/matrix-js-sdk#2392](https://github.com/matrix-org/matrix-js-sdk/pull/2392), [matrix-org/matrix-js-sdk#4961](https://github.com/matrix-org/matrix-js-sdk/issues/4961)

### memory-and-resource-usage

Domain report: [failure-modes/memory-and-resource-usage.md](failure-modes/memory-and-resource-usage.md) (1102 matching complaints).

#### C77. MEM-01 Resident memory proportional to the whole account (rooms, members, receipts, events)

ARCHITECTURAL. Affected: Riot/Element Web and Desktop 2017-2026, matrix-ios-sdk 2021, rust-sdk 2022-2023. Roughly 80 related items.

- **Symptom.** Gigabytes of RAM, OOM on launch, tabs killed by earlyoom, 4 GB allocation failures on reload, slow growth for days.
- **Root cause.** In-memory replica of the account: all room state, loaded members (never flushed), all receipts and the accumulated sync response stay resident; rust-sdk deserialised whole initial-sync responses.
- **Triggers.** Many rooms, big rooms, long uptime, initial sync, persisting during sleep.
- **What was tried.** Lazy loading (2018), accumulator tweaks, Sled cache limits; none bounded the working set. 2017 (#3307, #5660), 2018 (#6212), 2021 (#19314), 2022 (#22119), 2023 (#25264, rust-sdk#1378), 2024 (#27298).
- **Fabric invariant.** The database is the model; memory holds only the working set with byte-capped LRUs; RSS independent of rooms, members and receipts; sync responses applied room by room.
- **Regression test.** 2,000 rooms with 20 of 5,000 members plus streaming receipts: app RSS < 200 MB, agent < 40 MB after 1 h; opening/closing 100 rooms returns within 10% of baseline.
- **Evidence.** [element-hq/element-web#3307](https://github.com/element-hq/element-web/issues/3307), [element-hq/element-web#22119](https://github.com/element-hq/element-web/issues/22119), [element-hq/element-web#25264](https://github.com/element-hq/element-web/issues/25264), [element-hq/element-web#27298](https://github.com/element-hq/element-web/issues/27298)

#### C78. MEM-02 Timeline and media work proportional to loaded history, not to what is visible (voice messages, images)

ARCHITECTURAL. Affected: Element Web/Desktop 2016 and 2023-2026, Element X iOS 2023. Roughly 25 related items.

- **Symptom.** Chats with many voice messages freeze or crash; scrolling up reaches 6.4 GB then white screen; 5 GB after clicking through 30-40 chats; crash after long scrollback.
- **Root cause.** Every voice tile downloaded and decoded the whole audio to compute a waveform, each with its own never-terminated worker; loaded timeline events never released; full-resolution image decoding.
- **Triggers.** Bridged rooms full of voice notes, long scrollback, many room switches.
- **What was tried.** Shared playback worker (matrix-react-sdk#12520); core issue element-web#26239 still open. 2016 (#1691), 2023 (#26239, element-desktop#1268), 2024 (element-desktop#1867), 2026 (element-desktop#2765, #33647).
- **Fabric invariant.** Bounded materialised timeline window with eviction to DB; media decoded only for visible rows at display size through a shared fixed-concurrency pipeline; waveforms from event metadata, never whole-file decode per tile.
- **Regression test.** nio uploads 2,000 voice messages and 2,000 12 MP photos; scroll top to bottom and back: peak RSS < 400 MB, downloads only for visible rows, RSS returns near baseline.
- **Evidence.** [element-hq/element-web#26239](https://github.com/element-hq/element-web/issues/26239), [element-hq/element-desktop#2765](https://github.com/element-hq/element-desktop/issues/2765), [element-hq/element-web#33647](https://github.com/element-hq/element-web/issues/33647), [matrix-org/matrix-react-sdk#12520](https://github.com/matrix-org/matrix-react-sdk/pull/12520)

#### C79. MEM-08 Disk-full and quota exhaustion treated as fatal, silent or destructive

ARCHITECTURAL. Affected: Element Web/Desktop 2017-2026, riot-android 2016. Roughly 25 related items.

- **Symptom.** Keys lost when disk filled; sync silently stops; encrypted rooms empty; encryption reported disabled; store corrupted by OOM during save; failed token write later logs the user out and orphans the device.
- **Root cause.** Storage evicted or closed under pressure, write failures uncaught or swallowed, fallbacks that read stale data, non-atomic writes.
- **Triggers.** Low disk, browser quota, OOM during save, rotating refresh tokens.
- **What was tried.** Error surfacing patches; no systematic write-failure policy. 2016 (riot-android#540), 2017 (#4014), 2018 (#6120, #6879), 2021 (#18895, #18423, #19392), 2026 (#34866).
- **Fabric invariant.** All writes transactional; SQLITE_FULL/IOERR abort without deleting existing state; sync pauses with a visible disk-full state and resumes; secrets never deleted on write failure; tokens rotated only after durable storage.
- **Regression test.** Account dir on a 64 MB disk image filled during traffic: error shown, old state readable, resume after freeing space with no lost or duplicated events and all keys present.
- **Evidence.** [element-hq/element-web#4014](https://github.com/element-hq/element-web/issues/4014), [element-hq/element-web#18895](https://github.com/element-hq/element-web/issues/18895), [element-hq/element-web#18423](https://github.com/element-hq/element-web/issues/18423), [element-hq/element-web#34866](https://github.com/element-hq/element-web/issues/34866)

#### C80. MEM-04 Notification process leaks per event until killed, silently dropping notifications

ARCHITECTURAL. Affected: Element X iOS NSE 2023-2025, Element iOS NSE and share extension 2019-2022, matrix-ios-sdk 2022. Roughly 15 related items.

- **Symptom.** Only 2 of 10 messages notify; generic 'Message' bodies; extensions force-quit at memory limits; SIGKILL for holding shared DB locks.
- **Root cause.** Extension reused across pushes leaked 6-9 MB per push and exceeded ~24 MB; legacy NSE OOMed loading the sync store; Realm file locks held across suspension.
- **Triggers.** Several pushes in a row, large stores, app/extension contention.
- **What was tried.** NSE leak fixed with SDK changes (element-x-ios#2022), memory reductions (#3992), footprint logging (element-ios#3887). 2019 share extension, 2021 NSE OOM, 2023 NSE leak, 2025 further reductions.
- **Fabric invariant.** Fabric's agent RSS is flat over processed events and below a fixed budget; per-batch autorelease pools; cross-process lock and write transactions held only for bounded intervals.
- **Regression test.** Agent alone receives 10,000 mixed messages over 1 h; RSS slope < 1 KB/event and absolute < 40 MB; every notify-worthy event posts exactly one notification.
- **Evidence.** [element-hq/element-x-ios#1243](https://github.com/element-hq/element-x-ios/issues/1243), [element-hq/element-x-ios#1923](https://github.com/element-hq/element-x-ios/issues/1923), [element-hq/element-x-ios#2022](https://github.com/element-hq/element-x-ios/pull/2022), [element-hq/element-ios#3957](https://github.com/element-hq/element-ios/issues/3957)

### startup-and-initial-sync

Domain report: [failure-modes/startup-and-initial-sync.md](failure-modes/startup-and-initial-sync.md) (469 matching complaints).

#### C81. STARTUP-04 Startup hangs forever with no progress, error or escape

ARCHITECTURAL. Affected: Element Web/Desktop 2017-2026, Element X iOS and Android 2023-2025. Roughly 80 related items.

- **Symptom.** Infinite spinner until cache cleared; stuck on autostart; 'Setting up account' for hours; wedged because matrix.org or element.io is blocked; spinner after clock wound back; first-sync errors swallowed; restarting during spinner yields missing session data; silent fallback to memory store.
- **Root cause.** Linear startup scripts without per-step timeouts or error surfacing; dependencies on servers other than the user's; wall-clock based staleness of a session lock; persisted UI state crashing restore; store errors falling back silently.
- **Triggers.** Autostart at login, censorship, unclean shutdown plus clock changes, corrupted preferences, server limit errors.
- **What was tried.** Lock fix treating future claims as now (element-web#29558); per-case fixes. 2017 (#3971, #5519), 2018 (#7148), 2021 (#16503, #18625), 2023 (element-x-ios#2027), 2024 (#28168, #28187), 2025 (element-desktop#2755, #30829), 2026 (#33183).
- **Fabric invariant.** Startup is an explicit state machine with per-state timeout, progress and actionable error; no dependency on servers other than the account's homeserver; locks use liveness and monotonic leases (future leases expired); store open failure is an error, never a silent memory fallback.
- **Regression test.** Fault matrix (default servers blackholed, homeserver unreachable, stale lock with future lease, corrupt last-room preference, M_RESOURCE_LIMIT_EXCEEDED on first sync) each reaches interactive UI or an actionable error within 5 s.
- **Evidence.** [element-hq/element-web#3971](https://github.com/element-hq/element-web/issues/3971), [element-hq/element-web#28168](https://github.com/element-hq/element-web/issues/28168), [element-hq/element-web#29558](https://github.com/element-hq/element-web/pull/29558), [element-hq/element-desktop#2755](https://github.com/element-hq/element-desktop/issues/2755)

#### C82. STARTUP-01 Initial sync as one huge, non-resumable response with total-duration timeouts

ARCHITECTURAL. Affected: Riot Web and iOS 2016, hydrogen 2020-2021, Element Android 2020-2022, Desktop 2018, sliding sync proxy 2022-2023. Roughly 50 related items.

- **Symptom.** Initial sync never completes on slow links; 'Importing account' forever; 504s shown; killed during loading leaves no rooms or partial state shown as complete; server OOM generating responses.
- **Root cause.** Whole account in one response; client timeouts on total duration; no persisted progress; partial results written unmarked; response size and generation time grow with the account.
- **Triggers.** Large accounts, mobile or censored networks, app killed during login, slow servers.
- **What was tried.** Retry instead of timeout, connection-error handling (hydrogen#264), sliding sync. 2016 (#2737, element-ios#734), 2018 (#7131, #6292), 2020 (element-android#983, hydrogen#23), 2021 (#16749), 2022 (element-android#7516), 2023 (sliding-sync#16, #258).
- **Fabric invariant.** Initial sync incremental and resumable (MSC4186 windows or filtered /v3/sync with lazy members), each batch committed with its position; inactivity-based timeouts; kill at any point resumes without redoing or exposing half-applied rooms.
- **Regression test.** kill -9 at 20 random points during initial sync of 2,000 rooms; each restart resumes from stored position, no incomplete room shown, final store equals reference; 20 KB/s throttle completes.
- **Evidence.** [element-hq/element-web#2737](https://github.com/element-hq/element-web/issues/2737), [element-hq/element-ios#734](https://github.com/element-hq/element-ios/issues/734), [element-hq/element-web#16749](https://github.com/element-hq/element-web/issues/16749), [element-hq/riot-android#1292](https://github.com/element-hq/riot-android/issues/1292)

#### C83. STARTUP-02 Cold launch does O(account) work before the first useful frame

ARCHITECTURAL. Affected: Every client generation 2015-2026. Roughly 45 related items.

- **Symptom.** >20 s of 100% CPU at load (2015); launch slowed after encryption (2016); Element R 60+ s spinner; Element Web 30-35 s replay; Element X 200 ms to 4-5 s; Android 3 s vs Signal < 1 s.
- **Root cause.** Replaying all persisted state and building models for every room before showing anything; eager preview decryption; preloading low-priority lists; filters on cold caches; room info computations making network calls; serial per-room processing.
- **Triggers.** Large accounts, new features on the launch path.
- **What was tried.** Revert fuzzy search, remove is_encrypted from RoomInfo (rust-sdk#2421), Promise.all (js-sdk#5095). 2015 (#212), 2016 (riot-android#753), 2018 (#5935, riot-android#2709), 2023 (#26352, element-x-ios#1509), 2025-2026 (element-x-ios#4102, element-x-android#6501).
- **Fabric invariant.** First frame from one indexed query of precomputed room summary rows, no network, no decryption, no per-room model construction; launch-to-interactive budget in CI.
- **Regression test.** Seed 2,000 rooms and 100k events; measure process start to first room-list paint with network blocked; assert zero decrypts and zero requests before paint and budget met.
- **Evidence.** [element-hq/element-web#212](https://github.com/element-hq/element-web/issues/212), [element-hq/riot-android#753](https://github.com/element-hq/riot-android/issues/753), [matrix-org/matrix-js-sdk#5095](https://github.com/matrix-org/matrix-js-sdk/pull/5095), [element-hq/element-x-ios#1509](https://github.com/element-hq/element-x-ios/issues/1509)

#### C84. STARTUP-08 Long, blocking, non-resumable migrations at launch

ARCHITECTURAL. Affected: Element Desktop/Web Rust crypto migration 2024-2025, Element Android 2022-2025, Element iOS 2022. Roughly 25 related items.

- **Symptom.** 'Hang tight, we are updating Element' for hours across restarts; migration of 80,000 sessions then idle and DB cannot open; crash on launch with RealmMigrationNeededException; crash in setStore at launch.
- **Root cause.** Migrations run before UI on the main path without progress persistence, resumability or interruption recovery; missing migration steps for schema changes.
- **Triggers.** App updates on large stores, interrupted migrations, SDK upgrades.
- **What was tried.** Schema version bump (element-android#5245); migration fixes per release. 2022 (element-android#5243, element-ios#6187), 2024 (#26948, element-desktop#1849), 2025 (element-desktop#2242, element-android#9040).
- **Fabric invariant.** Small transactional versioned schema steps tested from every released schema; long data transforms run after first frame in resumable chunks with progress while the app stays usable; interruption resumes, never destructively restarts.
- **Regression test.** Fixture DBs for every released schema migrate in CI; largest data migration killed at 10 random points resumes to the same result as an uninterrupted run.
- **Evidence.** [element-hq/element-desktop#1849](https://github.com/element-hq/element-desktop/issues/1849), [element-hq/element-desktop#2242](https://github.com/element-hq/element-desktop/issues/2242), [element-hq/element-web#26948](https://github.com/element-hq/element-web/issues/26948), [element-hq/element-android#5243](https://github.com/element-hq/element-android/issues/5243)

### rooms-membership-invites-spaces-dms

Domain report: [failure-modes/rooms-membership-invites-spaces-dms.md](failure-modes/rooms-membership-invites-spaces-dms.md) (2837 matching complaints).

#### C85. Local room state diverges from server state (members, power levels, join rules) with no per-room resync

ARCHITECTURAL. Affected: element-web/js-sdk 2016-2026, element-ios 2025, sliding-sync proxy 2024, Synapse 2024-2026. Roughly 150 related items.

- **Symptom.** Members missing or shown as left. Power levels reset to 0 after reconnect. Wrong join rules. UTDs for others because the sender encrypted to an incomplete member list. Fixed only by 'clear cache and reload'.
- **Root cause.** Timeline state events were applied to current state in arrival order, which is wrong on forks or with late federation state. Lazy-loaded out-of-band members were merged with sync results using ad-hoc precedence, so a cached leave overrode a fresh /members result. A gappy sync never invalidated 'members fully loaded'. Derived power levels were cached on member objects. Partial initial syncs were persisted. State resets were treated as new state. js-sdk had to redesign around MSC4222 state_after (timeline no longer touches state).
- **Triggers.** Lazy-loading with leave/kick/rejoin cycles; gappy sync after sleep; Conduit/tuwunel lazy-loading on incremental syncs and omitting own member event; DAG forks; federation outages; state resets; sync processing crashing half-way
- **What was tried.** Point fixes for years. js-sdk redesign around state_after in late 2024. Synapse state_after still dropped memberships in Feb 2026 (synapse#19463 links 6 related open issues). Recurs with every new server (Conduit), sync mode (sliding sync) and SDK generation, from 2016 to 2026.
- **Fabric invariant.** Room state is a keyed map replaced only from server-declared snapshots (state_after, state block, GET /state). Timeline events never mutate it. Membership completeness is explicit and becomes partial on any limited sync. Encryption recipients are computed only from complete membership. Derived values are recomputed, never cached on members. Any room can be atomically re-fetched.
- **Regression test.** tuwunel plus 3 matrix-nio users with Fabric as Charlie. Replay the synapse#19478 kick/invite/rejoin sequence with Charlie's view switched away. Assert Fabric's members equal joined_members and that Bob decrypts Fabric's message. Fault injection: a proxy strips one m.room.member from a limited sync, and Fabric must re-fetch /members before encrypting.
- **Evidence.** [element-hq/synapse#16940](https://github.com/element-hq/synapse/issues/16940), [element-hq/synapse#19478](https://github.com/element-hq/synapse/issues/19478), [element-hq/synapse#19463](https://github.com/element-hq/synapse/pull/19463), [matrix-org/matrix-js-sdk#4487](https://github.com/matrix-org/matrix-js-sdk/pull/4487)

#### C86. Missing critical state makes the client send plaintext into an encrypted room

ARCHITECTURAL. Affected: riot-web 2017, element-web 2018-2022, element-ios 2021, element-android 2022, rust-sdk 2024. Roughly 40 related items.

- **Symptom.** Unencrypted messages sent into E2EE rooms, usually alongside 'Someone and N others' names and a missing avatar.
- **Root cause.** Encryption was a boolean derived from whatever local state was present. Missing m.room.encryption was read as 'not encrypted' with certainty. Causes: a sync processing crash left only create and member events; IndexedDB full; a room upgrade desync; lazy-loading; joinRoom resolving before crypto was ready; rust-sdk caching 'not encrypted' after enable_encryption. rust-sdk moved to a tri-state EncryptionState in 2025.
- **Triggers.** Exception mid-sync, disk full, room upgrade, sending immediately after join or after enabling encryption, group DM creation
- **What was tried.** Patches for years, then a type-level redesign in rust-sdk (EncryptionState::Unknown forces a state fetch, matrix-rust-sdk#4777). Every client family, 2017-2024
- **Fabric invariant.** Encryption state is a 3-valued enum and monotonic: once encrypted it is never cleared, stored apart from replaceable state. Sending plaintext requires NotEncrypted confirmed from a complete snapshot. Unknown blocks the send and fetches GET /rooms/{id}/state/m.room.encryption. DM creation always sets encryption in initial_state.
- **Regression test.** A proxy strips m.room.encryption from Fabric's join sync for an encrypted nio room. Fabric's send must be m.room.encrypted, preceded by a state GET. Send within 50 ms of an encryption-enabled event. SIGKILL between persisting create and the remaining state, then assert Unknown, not NotEncrypted, after restart.
- **Evidence.** [element-hq/element-web#19705](https://github.com/element-hq/element-web/issues/19705), [element-hq/element-web#6120](https://github.com/element-hq/element-web/issues/6120), [element-hq/element-web#8136](https://github.com/element-hq/element-web/issues/8136), [element-hq/element-ios#5184](https://github.com/element-hq/element-ios/issues/5184)

### room-list-ordering-and-filtering

Domain report: [failure-modes/room-list-ordering-and-filtering.md](failure-modes/room-list-ordering-and-filtering.md) (3219 matching complaints).

#### C87. List maintained by incremental event listeners misses triggers ('needs an extra message' to reorder or highlight)

ARCHITECTURAL. Affected: element-web 2015-2023, element-ios 2021-2022, Element X 2023-2024. Roughly 150 related items.

- **Symptom.** In encrypted rooms the preview updates but no reorder or highlight happens until a second message, even for mentions. Names not re-rendered after a rename. Pushed invite absent from the list. Previews don't update when keys arrive.
- **Root cause.** The list store recomputed only on specific event types. Asynchronous decryption completion, redactions and receipts were separate signals that code paths forgot. A refactor removed listeners (fixed by re-adding them in react-sdk#9494). Every new event type needs new wiring.
- **Triggers.** Late decryption, key arrival, threads, redactions, state-only changes, refactors
- **What was tried.** Whack-a-mole listener re-additions (react-sdk#7813, #9494). 2015 (element-web#5), 2018, 2021-2022 repeatedly, Element X 2023
- **Fabric invariant.** Each room's persisted RoomSummary is updated in the same transaction as the sync, decrypt, redaction or receipt that changed its inputs. The list is a query over summaries with store-driven change notifications, independent of event types.
- **Regression test.** nio sends a mention into an encrypted room, with the key delivered later. Fabric reorders and highlights within one sync of key arrival with no further messages. Repeat for rename, redaction and invite.
- **Evidence.** [element-hq/element-web#20859](https://github.com/element-hq/element-web/issues/20859), [matrix-org/matrix-react-sdk#7813](https://github.com/matrix-org/matrix-react-sdk/pull/7813), [element-hq/element-web#21416](https://github.com/element-hq/element-web/issues/21416), [element-hq/element-web#23554](https://github.com/element-hq/element-web/issues/23554)

#### C88. One bad room or exception empties or freezes the whole list (or sync)

ARCHITECTURAL. Affected: element-web 2020-2025, Element X 2023, rust-sdk 2025. Roughly 60 related items.

- **Symptom.** The list stays empty or in placeholder state on every restart. Soft crashes. Invalid mxids 'break sync entirely'. A custom join rule puts the SyncService into offline mode.
- **Root cause.** Element Web hard-coded notification categories, so one room with an unsent message threw a null-pointer exception and emptied the list (the fix explicitly did not address exception propagation). rust-sdk failed store serialization of an unknown enum variant and stopped the whole sync.
- **Triggers.** Unknown or custom enum values, malformed IDs, new event types, missing m.room.create
- **What was tried.** Per-case fixes, no isolation. 2020-2025
- **Fabric invariant.** Per-room fault isolation: a summary failure yields a degraded row plus a fault log, never list or sync failure. All protocol enums have unknown(String) that round-trips.
- **Regression test.** A proxy injects a custom join rule, an invalid mxid, an event missing content, and a room without create. Other rooms render, sync advances, restart works.
- **Evidence.** [matrix-org/matrix-react-sdk#6939](https://github.com/matrix-org/matrix-react-sdk/pull/6939), [element-hq/element-web#19373](https://github.com/element-hq/element-web/issues/19373), [element-hq/element-web#23635](https://github.com/element-hq/element-web/issues/23635), [element-hq/element-x-ios#761](https://github.com/element-hq/element-x-ios/issues/761)

### relations-edits-replies-reactions-threads

Domain report: [failure-modes/relations-edits-replies-reactions-threads.md](failure-modes/relations-edits-replies-reactions-threads.md) (2201 matching complaints).

#### C89. Thread messages dropped, invisible or stale

ARCHITECTURAL. Affected: element-web 2021-2023, element-meta 2023, Element X 2025. Roughly 135 related items.

- **Symptom.** Thread replies visible in previews/other clients but missing in thread; new replies in old threads invisible; own concurrent reply loses another's; partial threads after reload; blank room timeline on UTD thread root.
- **Root cause.** Thread.addEvent dropped events whose localTimestamp disagreed with arrival from sync vs /relations (element-web#26254); threads not created without loaded root (#26494, element-meta#2170); send/receive race (#24466, team declined to fix without refactor); UTD root broke whole timeline (#24054).
- **Triggers.** Old threads, mixed sources, concurrency, encrypted roots, visibility, reloads.
- **What was tried.** Timestamp logic removed in late 2023; threads model refactor deferred. 2021 to 2025.
- **Fabric invariant.** Thread = derived view of events with m.thread to root R in server order with gaps; existence independent of root load/decrypt/visibility (placeholder root); inserted by the per-room actor; bad events affect only their row.
- **Regression test.** Late joiner (joined visibility) sees new reply in placeholder-root thread; 40 interleaved replies from Fabric and nio all appear once in order; withheld-key root doesn't blank main timeline.
- **Evidence.** [element-hq/element-web#26254](https://github.com/element-hq/element-web/issues/26254), [matrix-org/matrix-js-sdk#3325](https://github.com/matrix-org/matrix-js-sdk/issues/3325), [element-hq/element-web#26494](https://github.com/element-hq/element-web/issues/26494), [element-hq/element-meta#2170](https://github.com/element-hq/element-meta/issues/2170)

#### C90. Redactions not propagated through derived views

ARCHITECTURAL. Affected: element-web 2016-2024, element-ios 2016, Element X 2023-2024, synapse ongoing. Roughly 100 related items.

- **Symptom.** Replies quoting deleted content, room list showing deleted messages or filenames, edit content surviving original's redaction, redacted m.room.encryption treated as unencrypted.
- **Root cause.** Redaction updated only the event, not copies: reply previews (element-x-ios#1021), previews rendering the unredacted m.replace (element-web#17893), SSA edit bound (element-web#10290), state model (element-meta#1501), member names (element-ios#443); server blank unredacted events (synapse#5950).
- **Triggers.** Moderation, quick deletes, edit-then-delete, redactions in later batches.
- **What was tried.** Preview fix reused timeline hiding logic in 2024 after ~4 years. 2016 to 2024.
- **Fabric invariant.** Redaction is one store transaction: strip per room version, invalidate relation rows and every derived value that read it (effective content, reply previews, summaries, notification content); security state stays monotonic; reply previews rendered from store at display time.
- **Regression test.** M, reply R, edit M', redact M: R shows deleted, preview omits M/M', search omits M'; nio admin redacts m.room.encryption: Fabric keeps encrypting.
- **Evidence.** [element-hq/element-x-ios#1021](https://github.com/element-hq/element-x-ios/issues/1021), [element-hq/element-x-ios#3068](https://github.com/element-hq/element-x-ios/issues/3068), [element-hq/element-web#17893](https://github.com/element-hq/element-web/issues/17893), [matrix-org/matrix-react-sdk#12434](https://github.com/matrix-org/matrix-react-sdk/pull/12434)

### media-attachments-thumbnails

Domain report: [failure-modes/media-attachments-thumbnails.md](failure-modes/media-attachments-thumbnails.md) (3200 matching complaints).

#### C91. MEDIA-02 Uploads outside the durable send queue: lost, stuck, uncancellable, timed out by duration

ARCHITECTURAL. Affected: Riot/Element Web 2015-2025, Element Android 2021-2026, Element X 2023-2025. Roughly 100 related items.

- **Symptom.** Uploads disappear silently; progress stuck at 100% on 413; give up after 30 s and delete themselves (possible duplicate); blocking modal on bad networks; no cancel; UI locked during upload; uploads hang forever; no error over size limit; slow uploads sent as plain files; 'Content-Length required' failures.
- **Root cause.** UI-owned upload code outside the outbox; total-duration timeouts; no pre-check of server limits; thumbnail failures downgrading the message type; chunked uploads without length; cancellation not wired through stages.
- **Triggers.** Slow or flaky networks, large files, server limits, app restarts.
- **What was tried.** Element X send queue for media (2024), per-bug fixes; Content-Length bug recurred in 2026. 2015 (#232), 2016 (#1663), 2018 (#7069, #6426), 2020 (#11975, #12847), 2022 (#21343, #22998), 2023 (element-x-ios#954, #1283, element-x-android#869), 2025 (element-x-android#4685, element-x-ios#4034), 2026 (element-android#9158).
- **Fabric invariant.** Media sends are persisted outbox entries with stages (prepare to temp file, upload with known length, progress, inactivity timeout and resumable retry, send event), cancellable at every stage, ordered with the room's queue, size-checked against m.upload.size; thumbnail failure never changes msgtype.
- **Regression test.** 20 KB/s with drops: 50 MB encrypted video, kill at 30%, restart: sent exactly once; cancel mid-upload: no event, empty outbox; 10 MB server limit vs 20 MB file: immediate error, no transfer.
- **Evidence.** [element-hq/element-web#232](https://github.com/element-hq/element-web/issues/232), [element-hq/element-web#11975](https://github.com/element-hq/element-web/issues/11975), [element-hq/element-web#21343](https://github.com/element-hq/element-web/issues/21343), [element-hq/element-x-ios#954](https://github.com/element-hq/element-x-ios/issues/954)

#### C92. MEDIA-04 Authenticated media migration broken by multiple URL-construction paths

ARCHITECTURAL. Affected: Element Web/Desktop 2024-2025, Synapse workers 2024, matrix-js-sdk 2025. Roughly 60 related items.

- **Symptom.** No media on servers enforcing the freeze; Files-panel downloads 404; desktop on deprecated endpoints; service worker failures in Firefox/private mode/production builds; silent download failures; redirects rewritten; Origin missing.
- **Root cause.** Media URLs built in many places migrated separately; reliance on a service worker to inject auth into image requests; server workers not registering endpoints.
- **Triggers.** Servers disabling unauthenticated media (spec v1.11).
- **What was tried.** Per-surface patches over months. 2024 (#28011, #27759, element-desktop#1911, #28370), 2025 (#29014, #29865, element-desktop#2084).
- **Fabric invariant.** Exactly one component converts mxc to bytes or file URLs, choosing /_matrix/client/v1/media with the token when the server advertises v1.11+, following redirects, never embedding tokens in URLs given to other processes; no other code builds media URLs.
- **Regression test.** tuwunel with unauthenticated media disabled; exercise every surface; proxy sees zero /_matrix/media/v3 or r0 requests; lint fails on _matrix/media outside the media client.
- **Evidence.** [element-hq/element-web#28011](https://github.com/element-hq/element-web/issues/28011), [element-hq/element-desktop#1911](https://github.com/element-hq/element-desktop/issues/1911), [element-hq/element-web#29014](https://github.com/element-hq/element-web/issues/29014), [element-hq/element-web#28370](https://github.com/element-hq/element-web/issues/28370)

#### C93. MEDIA-01 Untrusted media metadata crashes clients or breaks layout

ARCHITECTURAL. Affected: Element iOS 2023, Element X Android 2023-2026, Element Android 2019-2023, Element Web 2017-2025; bridges as senders. Roughly 45 related items.

- **Symptom.** Crash loops from size as string; crash on width 100000 or missing height; invisible images with w/h 0; 400s from non-integer thumbnail widths; swapped dimensions for EXIF-rotated photos; scroll jumps and an infinite scroll-jump loop as images load.
- **Root cause.** Media info decoded as trusted ints, computed floats passed to the thumbnail API, inconsistent sender metadata, no reserved space or reconciliation without anchor preservation.
- **Triggers.** Bots and bridges, buggy clients, EXIF orientation, malformed events.
- **What was tried.** Per-crash fixes and validation added piecemeal; space reservation regressed in 2023. 2017 (#4423), 2019 (element-android#363, #9690), 2020 (element-android#1628), 2021 (#18616), 2023 (element-ios#7406, #25082, element-android#8609), 2025 (element-x-ios#3786), 2026 (element-x-android#6163, #6415).
- **Fabric invariant.** Media content decodes into validated types (clamped positive integer dimensions, integer sizes or unknown); layout reserves clamped orientation-normalised space and reconciles with anchor preservation; Fabric's uploads write integer post-orientation dimensions.
- **Regression test.** nio sends a corpus of malformed media events (string size, huge, negative, float, missing, swapped, contradicting thumbnails); no crash, placeholders render, thumbnail requests integer-only, anchor stable while loading.
- **Evidence.** [element-hq/element-ios#7406](https://github.com/element-hq/element-ios/issues/7406), [element-hq/element-x-android#6163](https://github.com/element-hq/element-x-android/issues/6163), [element-hq/element-android#8609](https://github.com/element-hq/element-android/issues/8609), [element-hq/element-web#9690](https://github.com/element-hq/element-web/issues/9690)

#### C94. MEDIA-06 Media send path decides encryption separately, sending plaintext into encrypted rooms

ARCHITECTURAL. Affected: Element iOS 2021-2024 (app, share extension, NSE). Roughly 8 related items.

- **Symptom.** Image sent unencrypted to an encrypted room; plaintext messages when room state missing; share-extension images with duplicate Megolm index and permanent UTD; NSE encrypting events risking key reuse.
- **Root cause.** Image path queried the encryption algorithm from the crypto store before it was stored (text path stored it earlier on typing); encryption derived from incomplete state; multiple processes using one outbound session.
- **Triggers.** First send after login or reinstall, sends from extensions, races with state loading.
- **What was tried.** Call shareEncryptionKeys when the action menu opens (element-ios#5567), a timing patch. 2021 (element-ios#5184), 2022 (#5564), 2023 (#7499), 2024 (#7751).
- **Fabric invariant.** 'Room is encrypted' is monotonic room state; every send type goes through one function requiring an encryption decision from it; unknown state waits instead of defaulting to plaintext; only the lock holder encrypts.
- **Regression test.** Races: enable encryption mid-way through an image send; send before state loads; app and agent sending during handover; proxy sees only m.room.encrypted and no reused Megolm index.
- **Evidence.** [element-hq/element-ios#5564](https://github.com/element-hq/element-ios/issues/5564), [element-hq/element-ios#5567](https://github.com/element-hq/element-ios/pull/5567), [element-hq/element-ios#5184](https://github.com/element-hq/element-ios/issues/5184), [element-hq/element-ios#7499](https://github.com/element-hq/element-ios/issues/7499)

### search

Domain report: [failure-modes/search.md](failure-modes/search.md) (1804 matching complaints).

#### C95. SEARCH-01 Separate, fragile local index for encrypted search (initialisation, keys, locks, corruption, crashes)

ARCHITECTURAL. Affected: Element Desktop (Seshat) 2020-2026. Roughly 90 related items.

- **Symptom.** 'Message search initialisation failed'; invalid passphrase the user never set; crash fetching the index passphrase; db locked or corrupt; native module segfaults; indexer error dialog after every sync; search all rooms crashes; 2026 'database is locked'.
- **Root cause.** Seshat is a second database (SQLCipher plus Tantivy) with its own keyring passphrase, lifecycle and native boundary; state diverges from the event store; failures swallowed or surfaced per sync; glibc and Electron coupling.
- **Triggers.** Keyring problems, unclean shutdowns, concurrent access, distro updates.
- **What was tried.** Error surfacing and passphrase fixes; recurring init and lock failures. 2020 (#12791, #13123, #14229), 2021 (element-desktop#904, #16140), 2022 (#20836, #21158), 2023 (#24300, #24981), 2024 (element-desktop#1822), 2026 (#33376, #33501).
- **Fabric invariant.** Full-text index is an FTS5 table in the same SQLite database as events, encrypted with the same key, updated in the same transaction; no separate passphrase or process; damage detected by integrity-check and rebuilt locally without network.
- **Regression test.** Index 200k events, kill -9 during indexing 10 times, corrupt an FTS shadow byte: integrity check detects, local rebuild restores identical results; keychain double failure does not affect search once the store opens.
- **Evidence.** [element-hq/element-desktop#904](https://github.com/element-hq/element-desktop/issues/904), [element-hq/element-web#20836](https://github.com/element-hq/element-web/issues/20836), [element-hq/element-web#12791](https://github.com/element-hq/element-web/issues/12791), [element-hq/element-web#33501](https://github.com/element-hq/element-web/issues/33501)

#### C96. SEARCH-02 Incomplete index coverage: crawler stalls, depends on backup keys, UI doesn't say

ARCHITECTURAL. Affected: Element Desktop 2020-2025. Roughly 35 related items.

- **Symptom.** No results for messages not yet scrolled to, without warning; older unencrypted messages in now-encrypted rooms unsearchable; rooms never fully indexed; crawler loops on an invalid avatar URL; stalls needing backup keys; no results despite index.
- **Root cause.** Per-room crawler stopping or looping on one bad event; UTDs skipped and never revisited; encrypted-only local indexing; coverage untracked.
- **Triggers.** New desktop sessions, malformed events, missing keys.
- **What was tried.** Crawler fixes per report; warning issue open since 2021. 2020 (#13682, #14407, #32347), 2021 (#32253, #32266), 2023 (element-desktop#959), 2024 (#28683), 2025 (element-desktop#2697).
- **Fabric invariant.** Every stored event indexed when plaintext becomes available, including late keys via the session index; per-event failures recorded and skipped; per-room coverage tracked; resumable back-fill; results state coverage.
- **Regression test.** Room with 1,000 messages including one malformed and 50 UTDs: 949 searchable plus coverage; deliver keys: 50 become searchable; search spans a mid-room encryption switch.
- **Evidence.** [element-hq/element-web#32253](https://github.com/element-hq/element-web/issues/32253), [element-hq/element-desktop#959](https://github.com/element-hq/element-desktop/issues/959), [element-hq/element-desktop#2697](https://github.com/element-hq/element-desktop/issues/2697), [element-hq/element-web#13682](https://github.com/element-hq/element-web/issues/13682)

### rendering-formatting-text-html-markdown-emoji

Domain report: [failure-modes/rendering-formatting-text-html-markdown-emoji.md](failure-modes/rendering-formatting-text-html-markdown-emoji.md) (4687 matching complaints).

#### C97. RENDER-01 Poison events: one malformed or unusual event crashes the room or the app

ARCHITECTURAL. Affected: Element Android 2021-2023, Element X Android 2023-2026, Element iOS 2018-2023, Element X iOS 2026, hydrogen 2021, Riot Web 2016. Roughly 45 related items.

- **Symptom.** Opening a room crashes every time or the app crash-loops at launch; triggers include size as string, huge width, missing height, empty status emoji, missing body, empty alt text, specific emoji on some OS versions, emoji in code blocks or view source.
- **Root cause.** Decoders assume field types; renderers call platform text APIs with invalid ranges or mutate models during binding; one render failure propagates to the list or process.
- **Triggers.** Bots, bridges, custom clients, new emoji, OS text API quirks.
- **What was tried.** A hotfix per crash (a dozen emoji hotfixes in December 2021 alone). 2016 (#2357), 2018 (element-ios#2080), 2021 (element-android#4691, #4743, #4769, #4794, hydrogen#352), 2022 (element-android#4845), 2023 (element-ios#7406, element-x-android#955), 2026 (element-x-android#6163, element-x-ios#6191).
- **Fabric invariant.** Decoding any event is total (typed view plus raw JSON, invalid fields become unknown); rendering per row cannot affect other rows or the process; invalid rows render an 'unsupported event' tile; text ranges by grapheme cluster on the same string instance; fuzzing in CI.
- **Regression test.** nio sends a 10,000-event fuzz corpus (wrong types, huge numbers, invalid surrogates, deep HTML, 1 MB bodies, all emoji sequences); scrolling end to end never crashes and every event renders; a fuzz target runs decode plus layout in CI.
- **Evidence.** [element-hq/element-ios#7406](https://github.com/element-hq/element-ios/issues/7406), [element-hq/element-x-android#6163](https://github.com/element-hq/element-x-android/issues/6163), [element-hq/element-x-ios#6191](https://github.com/element-hq/element-x-ios/issues/6191), [element-hq/element-android#4691](https://github.com/element-hq/element-android/issues/4691)

#### C98. RENDER-02 User content fed into template, regex or Markdown engines that re-scan it

ARCHITECTURAL. Affected: Element Web 2018-2021, Element iOS 2021, Element Android 2022. Roughly 10 related items.

- **Symptom.** Client freezes and leaks on a message containing %(message)s; '[Anything]:[Anything]' sent as an empty body; inline tags replaced with 'raw HTML omitted'; dollar signs mangle messages as LaTeX; double dollar crashes; emoji auto-replace mid-word.
- **Root cause.** i18n substitution loop re-scanning substituted user text; Markdown link-reference definitions consuming the message and the empty output sent; cmark stripping unknown inline HTML; greedy math delimiters; unanchored replacements.
- **Triggers.** Crafted or unlucky message content.
- **What was tried.** Template loop fixed as a security issue; others patched individually. 2018 (#7013), 2020 (#15846), 2021 (#18314, element-ios#4239, #19472), 2022 (element-android#6640).
- **Fabric invariant.** Localisation formatting single-pass positional (arguments never re-scanned); no backtracking regex on unbounded user text; composer never sends text shorter than what the user sees without preview and falls back to literal; replacements at word boundaries only.
- **Regression test.** Corpus with %(message)s, %@, {0}, [a]:[b], <client>, $5 and $10, $$x$$, 100 KB of '((((', shortcodes inside words: non-empty body equals visible text, renders within budget, preview literal.
- **Evidence.** [element-hq/element-web#18314](https://github.com/element-hq/element-web/issues/18314), [element-hq/element-web#7013](https://github.com/element-hq/element-web/issues/7013), [element-hq/element-ios#4239](https://github.com/element-hq/element-ios/issues/4239), [element-hq/element-web#15846](https://github.com/element-hq/element-web/issues/15846)

### desktop-native-integration-ui-ux

Domain report: [failure-modes/desktop-native-integration-ui-ux.md](failure-modes/desktop-native-integration-ui-ux.md) (5931 matching complaints).

#### C99. DESKTOP-01 OS secret-store failures treated as 'no secret', destroying or orphaning the session

ARCHITECTURAL. Affected: Element Desktop 2020-2026 on Linux, Windows and macOS. Roughly 40 related items.

- **Symptom.** 'Unable to restore session'; bad MAC decrypting the access token; logged out after one failed keyring access; messages undecryptable after wake until restart; backend change makes the app refuse to start; search passphrase unreadable; reinstall auto-logs into the old session; logout leaves items.
- **Root cause.** Pickle key protecting the token and crypto store kept in the OS keyring; transient read failures (locked, DBus missing, password manager not yet unlocked) treated as absence, leading to new key generation or data clearing; errors not distinguished; incomplete cleanup.
- **Triggers.** Autostart before keyring unlock, wake with locking password managers, sandboxes, OS upgrades, reinstall.
- **What was tried.** SafeStorage migration and error dialogs; failures continued. 2020-2021 (#32279), 2022 (#23859), 2023 (element-desktop#1077, #24300), 2024 (element-desktop#1816, #32121), 2025 (#32416, element-desktop#2420, #32019), 2026 (element-desktop#2822).
- **Fabric invariant.** Typed keychain results (found, notFound, locked or interaction-not-allowed, denied, unavailable); only notFound on a never-initialised store may create secrets; other failures leave data untouched and wait/retry; shared access group and stable signing identity for app and agent; logout deletes every Fabric item.
- **Regression test.** Keychain double returns errSecInteractionNotAllowed then succeeds after 30 s: waiting state, no store writes or deletes, then session opens; agent with errSecAuthFailed backs off; after logout no Fabric items remain.
- **Evidence.** [element-hq/element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), [element-hq/element-web#32121](https://github.com/element-hq/element-web/issues/32121), [element-hq/element-web#32279](https://github.com/element-hq/element-web/issues/32279), [element-hq/element-desktop#2822](https://github.com/element-hq/element-desktop/issues/2822)

#### C100. DESKTOP-02 Single-instance and cross-process ownership locks that hang, race or corrupt

ARCHITECTURAL. Affected: Element Web/Desktop 2021-2025, Element iOS share extension and NSE 2022-2024, matrix-ios-sdk 2022, rust-sdk 2023-2025. Roughly 20 related items.

- **Symptom.** 'Open in another window' spinner after unclean shutdown with clock wound back; session errors after restart during spinner; duplicate Megolm indexes from extensions; SIGKILL for held file locks; lease lock contention slowing the SDK.
- **Root cause.** Wall-clock staleness; locks as rows in the hot database contending with its write lock; multiple processes performing crypto writes; locks held across suspension.
- **Triggers.** Unclean shutdowns, clock changes, extensions or second processes sending, suspension.
- **What was tried.** Future claims treated as now (element-web#29558); time-lease locks (rust-sdk#2140) later found to contend (#5554). 2021 (#18625), 2022 (matrix-ios-sdk#1452), 2023 (element-ios#7499), 2024 (#28168, element-ios#7751), 2025 (rust-sdk#5554).
- **Fabric invariant.** Ownership is an OS advisory lock on a dedicated file plus a lease with pid, boot session id and monotonic deadline; staleness by liveness and monotonic time, future leases expired; taken per sync cycle outside the hot DB; only the owner performs Olm/Megolm writes.
- **Regression test.** kill -9 owner, other process acquires within 1 s; clock injected 1 h ahead then restored: immediate acquisition; 10 minutes of ownership toggles with nio encrypted traffic: each Megolm index once, each to-device once, no duplicate or missed notification.
- **Evidence.** [element-hq/element-web#28168](https://github.com/element-hq/element-web/issues/28168), [element-hq/element-web#29558](https://github.com/element-hq/element-web/pull/29558), [matrix-org/matrix-rust-sdk#5554](https://github.com/matrix-org/matrix-rust-sdk/issues/5554), [matrix-org/matrix-ios-sdk#1452](https://github.com/matrix-org/matrix-ios-sdk/issues/1452)

#### C101. DESKTOP-12 Credentials and crypto state split by updates, reinstalls, data clearing or device transfer

ARCHITECTURAL. Affected: Riot Desktop/Web 2018-2019, Element X iOS 2023, Element Desktop Windows 2025. Roughly 10 related items.

- **Symptom.** Every desktop update changed the identity key while keeping the device id (everything undecryptable); logged out after update; device keys changed after clearing storage; phone transfer moved the keychain but not the crypto DB so verification failed; reinstall logged into the old session.
- **Root cause.** Token and device id stored separately from the Olm account; when one side survived alone, the client reused the device id with a new or missing account.
- **Triggers.** Updates changing storage paths, data clearing, device migration, reinstall, keychain sync.
- **What was tried.** Storage path fixes; Element X detection of mismatched transfers. 2018 (#6808, #6647, #6621), 2019 (#9107), 2023 (element-x-ios#1947), 2025 (#32019).
- **Fabric invariant.** Credentials and Olm account are bound (store records device id and identity key; keychain item records store id); any missing side or mismatch means never reusing the device id: discard the orphan, log out server-side if possible, fresh login; keychain items non-synchronizable and ThisDeviceOnly.
- **Regression test.** Delete store keep keychain, delete keychain keep store, swap in another account's store: each leads to fresh login without reusing the old device id; no synchronizable items exist.
- **Evidence.** [element-hq/element-web#6808](https://github.com/element-hq/element-web/issues/6808), [element-hq/element-web#9107](https://github.com/element-hq/element-web/issues/9107), [element-hq/element-x-ios#1947](https://github.com/element-hq/element-x-ios/issues/1947), [element-hq/element-web#32019](https://github.com/element-hq/element-web/issues/32019)

### accessibility-i18n-input

Domain report: [failure-modes/accessibility-i18n-input.md](failure-modes/accessibility-i18n-input.md) (2194 matching complaints).

#### C102. I18N-02 Custom-rendered timeline and controls invisible or noisy to screen readers

ARCHITECTURAL. Affected: Element X iOS 2023-2025, Element iOS 2017-2022, Element Web 2016-2023, Element Android 2023. Roughly 120 related items.

- **Symptom.** VoiceOver users cannot read conversations or compose; receipts read as unlabeled images; context menus unreachable; actions only on hover; time announced on every message; receipts noisy; unlabeled call and play buttons.
- **Root cause.** Custom views without accessibility elements; hover or long-press only actions; decorative and live elements not hidden; refactors without accessibility tests.
- **Triggers.** VoiceOver, NVDA, Orca, TalkBack users.
- **What was tried.** Per-view fixes after reports; regressions recur. 2016 (#2716), 2017 (#5696), 2019 (#11082), 2021 (#18358), 2022 (element-ios#6456), 2023 (element-x-ios#1488, #1139), 2025 (element-x-ios#4696).
- **Fabric invariant.** Every timeline row exposes an accessibility element (role, label with sender, plain body and time) with custom actions (reply, react, edit, thread, copy, view source); receipts summarised or hidden; new messages announced once and rate-limited; every control labelled, enforced by an AX-tree test.
- **Regression test.** In-process audit of NSAccessibility children: every interactive element labelled; rows have expected labels and actions; reply action opens reply composer; 100-message flood stays within announcement limits.
- **Evidence.** [element-hq/element-x-ios#4696](https://github.com/element-hq/element-x-ios/issues/4696), [element-hq/element-x-ios#1488](https://github.com/element-hq/element-x-ios/issues/1488), [element-hq/element-ios#6456](https://github.com/element-hq/element-ios/issues/6456), [element-hq/element-web#11082](https://github.com/element-hq/element-web/issues/11082)

#### C103. I18N-01 IME composition broken by composer logic (CJK, Hangul, pinyin, dead keys, accent picker)

ARCHITECTURAL. Affected: Element Web/Desktop 2017-2025 (Slate, CIDER, RTE), Element iOS RTE 2022, Element Android 2022, Element iOS 2023. Roughly 80 related items.

- **Symptom.** Last CJK word or Korean syllable not sent on Enter; candidate selection corrupts input; Latin choice in Chinese IME on macOS removes compositions; edit composer swallows pinyin; newline inserted during composition; IME flashes; dead keys and accent picker insert wrong characters; iOS RTE broke CJK entirely.
- **Root cause.** Composer acts on Enter, autocomplete, re-render and Markdown while text is marked; async composition handling lets a new composition start before the previous commit finishes; editor re-renders under the IME.
- **Triggers.** Any IME user, dead-key layouts, macOS accent picker.
- **What was tried.** Each composer rewrite needed new IME fixes (matrix-react-sdk#4339 Hangul). 2017 (#5495), 2018 (#7665, #7440, #7535, #7419), 2019 (#10646, #10913, #9740), 2020 (#12181), 2022 (#22526, element-ios#6983), 2023 (element-ios#7686), 2025 (#32057).
- **Fabric invariant.** While hasMarkedText is true, Return commits per the input method and never sends, and no Fabric logic modifies text storage; composer reactions run after commit synchronously with input events; dead keys and accent picker pass through NSTextInputClient untouched.
- **Regression test.** Drive NSTextInputClient with Japanese, Korean jamo, pinyin candidates, dead-key acute plus e, accent picker replacement; sent body equals committed text and nothing is sent during composition.
- **Evidence.** [element-hq/element-web#5495](https://github.com/element-hq/element-web/issues/5495), [element-hq/element-web#7665](https://github.com/element-hq/element-web/issues/7665), [element-hq/element-web#10913](https://github.com/element-hq/element-web/issues/10913), [matrix-org/matrix-react-sdk#4339](https://github.com/matrix-org/matrix-react-sdk/pull/4339)

#### C104. I18N-04 Localised strings that crash or break features, including notifications

ARCHITECTURAL. Affected: Element Android 2021, Element X Android 2026, Element iOS 2021, Element Web 2017-2026. Roughly 25 related items.

- **Symptom.** No notifications at all in Hebrew (broken, RTL-reversed placeholders crashed notification creation); crash on polls in Simplified Chinese; raw key as notification title in Japanese; raw placeholders in Portuguese and Esperanto; wrong word order in Catalan.
- **Root cause.** Translations accepted without placeholder validation; RTL editing reversing tokens; formatting that throws; no base-language fallback; notification construction dependent on localisation succeeding.
- **Triggers.** Non-English locales, translation platform syncs.
- **What was tried.** String-by-string fixes; lint did not catch them. 2017 (#5667), 2021 (element-android#4631, element-ios#3908, #17597), 2026 (element-x-android#7596, #35061).
- **Fabric invariant.** Every localised format string tested against the base for placeholder count, positions and types; formatting never throws (fault log plus base string); notification title/body have a non-localised fallback so localisation can never suppress a notification; user content only as arguments.
- **Regression test.** All locales times all keys formatted with typed samples: no failures or unreplaced placeholders; per locale, notifications for message, mention, invite, call and DM have non-empty title and body.
- **Evidence.** [element-hq/element-android#4631](https://github.com/element-hq/element-android/issues/4631), [element-hq/element-x-android#7596](https://github.com/element-hq/element-x-android/issues/7596), [element-hq/element-ios#3908](https://github.com/element-hq/element-ios/issues/3908), [element-hq/element-web#35061](https://github.com/element-hq/element-web/issues/35061)

#### C105. I18N-09 Locale-sensitive string operations applied to protocol data (Turkish I)

ARCHITECTURAL. Affected: riot-android 2017-2019, Riot Desktop 2016. Roughly 8 related items.

- **Symptom.** Login fails with device language Turkish while web works; photo sending fails in Turkish; crash opening rooms depending on app language; device name built from a function reference.
- **Root cause.** Locale-sensitive case conversion of identifiers and machine strings; careless string building of identifiers.
- **Triggers.** Turkish, Azerbaijani and other locales with special casing; Arabic-Indic digits.
- **What was tried.** Per-bug fixes. 2016 (#2701), 2017 (riot-android#1148, #1300), 2019 (riot-android#3123).
- **Fabric invariant.** Protocol identifiers are typed and compared byte-exactly; required case-insensitivity uses explicit ASCII folding; localized case mapping, Locale.current formatting and NumberFormatter never touch wire data; numbers in URLs and JSON use the POSIX locale.
- **Regression test.** Run the interop suite under tr_TR, ar_EG and fa_IR; proxy asserts request paths, queries and JSON bodies byte-identical to an en_US_POSIX run.
- **Evidence.** [element-hq/riot-android#1148](https://github.com/element-hq/riot-android/issues/1148), [element-hq/riot-android#3123](https://github.com/element-hq/riot-android/issues/3123), [element-hq/riot-android#1300](https://github.com/element-hq/riot-android/issues/1300), [element-hq/element-web#2701](https://github.com/element-hq/element-web/issues/2701)

### voip-calls

Domain report: [failure-modes/voip-calls.md](failure-modes/voip-calls.md) (2770 matching complaints).

#### C106. Incoming call ring missed or late

ARCHITECTURAL. Affected: riot-android 2018, element-ios 2020-2021, element-android 2022-2024, element-x-android/ios 2024-2026, Sygnal. Roughly 70 related items.

- **Symptom.** Other devices ring, phone silent or rings minutes late; generic notification instead of ring; no ring in background or with own ntfy; caller gives up after 30 s
- **Root cause.** Ring treated like any notification: call notify undecryptable in time; head-of-line blocking behind encryption_keys event fetch; missing m.room.create so power levels unknown and call rules filtered out (rust-sdk#5486); one bad event dropped the whole batch (EXA#5137); background service start forbidden; call notify filtered by push rules; async decryption missed by handlers
- **Triggers.** Encrypted DMs, new Megolm session, several call events together, sleeping device, slow push, strict windows
- **What was tried.** Point fixes 2017-2026; EXA#4390 still open 2017-2026
- **Fabric invariant.** Call-starting events processed first in each batch with full context; undecryptable ones retried until lifetime and in DMs ring as 'Incoming call from sender' anyway; failures elsewhere never delay the ring; ring lasts the declared lifetime
- **Regression test.** [fault injection] Encrypted DM: nio sends 50 messages then m.call.invite and an m.rtc.notification, proxy holds key 5 s, malformed event in batch; alert within 6 s before message notifications, lasting until lifetime
- **Evidence.** [element-hq/element-x-android#4390](https://github.com/element-hq/element-x-android/issues/4390), [element-hq/element-x-android#5113](https://github.com/element-hq/element-x-android/issues/5113), [matrix-org/matrix-rust-sdk#5486](https://github.com/matrix-org/matrix-rust-sdk/pull/5486), [element-hq/element-x-android#5137](https://github.com/element-hq/element-x-android/pull/5137)

## Architecture checklist

The architecture must answer every item explicitly: name the mechanism that makes the failure impossible by construction and the test that proves it. The 24 laws above come first; then every critical architectural failure mode by id.

- [ ] Law 1
- [ ] Law 2
- [ ] Law 3
- [ ] Law 4
- [ ] Law 5
- [ ] Law 6
- [ ] Law 7
- [ ] Law 8
- [ ] Law 9
- [ ] Law 10
- [ ] Law 11
- [ ] Law 12
- [ ] Law 13
- [ ] Law 14
- [ ] Law 15
- [ ] Law 16
- [ ] Law 17
- [ ] Law 18
- [ ] Law 19
- [ ] Law 20
- [ ] Law 21
- [ ] Law 22
- [ ] Law 23
- [ ] Law 24
- [ ] C1. Notifications driven by transient triggers instead of derived from synced state (notifications-missed-delayed-wrong)
- [ ] C2. Background sync stops or latches with no recovery and no user signal (notifications-missed-delayed-wrong)
- [ ] C3. Two processes share sync and crypto: stale caches, wedged Olm sessions, lost to-device, refresh-token races (notifications-missed-delayed-wrong)
- [ ] C4. Encrypted rooms: push decisions made by a server that cannot read the event; incomplete local push context (notifications-missed-delayed-wrong)
- [ ] C5. Read receipts sent when the user did not actually see the message (notifications-missed-delayed-wrong)
- [ ] C6. Store-encryption key in the OS keychain lost, locked or overwritten (e2ee-multi-process-and-store-integrity)
- [ ] C7. Schema migrations corrupt or brick the store (e2ee-multi-process-and-store-integrity)
- [ ] C8. Several processes mutate crypto state concurrently (e2ee-multi-process-and-store-integrity)
- [ ] C9. Credentials survive while the crypto store is lost, so the device gets new identity keys (e2ee-multi-process-and-store-integrity)
- [ ] C10. Ratchet state and sync position not persisted atomically and durably (e2ee-multi-process-and-store-integrity)
- [ ] C11. Lease-based cross-process locks fail under suspension and drop (e2ee-multi-process-and-store-integrity)
- [ ] C12. Two sync consumers or two app instances run for one device (e2ee-multi-process-and-store-integrity)
- [ ] C13. A restored, copied or transferred store rolls back Olm state (e2ee-multi-process-and-store-integrity)
- [ ] C14. In-memory caches go stale after another process writes (e2ee-multi-process-and-store-integrity)
- [ ] C15. App keeps running with a broken crypto store, or treats transient errors as permanent (e2ee-multi-process-and-store-integrity)
- [ ] C16. Sync loop dies or stalls silently (sync-correctness-and-state)
- [ ] C17. Lazy-loaded membership stale after gaps; Synapse behaviour encoded as protocol (sync-correctness-and-state)
- [ ] C18. Sync position persisted separately from the data it acknowledges (sync-correctness-and-state)
- [ ] C19. More than one consumer acknowledging the same device's sync stream (sync-correctness-and-state)
- [ ] C20. Sync responses applied non-atomically or on the UI thread (sync-correctness-and-state)
- [ ] C21. Gap detection trusts the limited flag or a wrong heuristic (sync-correctness-and-state)
- [ ] C23. No self-healing: 'clear cache and reload' is the universal fix (storage-cache-migrations-data-loss)
- [ ] C24. Schema migrations slow with no feedback, block launch, half-applied, can't downgrade (storage-cache-migrations-data-loss)
- [ ] C25. Sync persistence not atomic: the token advances without the data (storage-cache-migrations-data-loss)
- [ ] C26. Write failures (disk full, quota, I/O) silent or misinterpreted (storage-cache-migrations-data-loss)
- [ ] C27. Multiple processes or tabs sharing one store: stale caches, leases expiring during suspension, 'database is locked', one process clearing another's data (storage-cache-migrations-data-loss)
- [ ] C28. Monolithic cache blobs: size limits, failures to persist, slow startup (storage-cache-migrations-data-loss)
- [ ] C29. Store encryption keys lost or inaccessible, making the whole store unreadable (storage-cache-migrations-data-loss)
- [ ] C30. Recovery UX that wipes data on error (storage-cache-migrations-data-loss)
- [ ] C31. Encryption prerequisites block or wedge sending (message-sending-local-echo-retries)
- [ ] C32. Outgoing messages not durable from the moment of send (message-sending-local-echo-retries)
- [ ] C33. Media sends not queued, not resumable, or sent to the wrong room (message-sending-local-echo-retries)
- [ ] C34. Encrypted pending events coupled to crypto state (message-sending-local-echo-retries)
- [ ] C35. Sending into a room whose state is not yet synced (message-sending-local-echo-retries)
- [ ] C36. One-time keys desynchronise between client and server (e2ee-unable-to-decrypt)
- [ ] C37. Olm sessions wedge (ratchet forks or rolls back) and unwedging is incomplete (e2ee-unable-to-decrypt)
- [ ] C38. Sender encrypts for a stale set of recipients (membership and device-list lag) (e2ee-unable-to-decrypt)
- [ ] C39. Outgoing key distribution is fire-and-forget (room event sent without its keys) (e2ee-unable-to-decrypt)
- [ ] C40. Incoming to-device messages acknowledged before they are durably processed (e2ee-unable-to-decrypt)
- [ ] C41. A second process reuses a Megolm outbound session (duplicate message index) (e2ee-unable-to-decrypt)
- [ ] C42. Server-computed counts trusted though wrong for E2EE and buggy in Synapse (unread-counts-badges-receipts)
- [ ] C43. No persisted event order, so receipts are ambiguous (unread-counts-badges-receipts)
- [ ] C44. Gaps not represented end to end, so blocks of history silently vanish (timeline-ordering-gaps-pagination-scroll)
- [ ] C45. Overlapping results spliced in the wrong place: mangled order (timeline-ordering-gaps-pagination-scroll)
- [ ] C46. Spec-optional fields treated as required; Synapse quirks treated as spec (server-misbehaviour-and-client-resilience)
- [ ] C47. One malformed item poisons sync, a room or the store (strict decoding) (server-misbehaviour-and-client-resilience)
- [ ] C48. Authentication edge cases surfacing from the server (server-misbehaviour-and-client-resilience)
- [ ] C49. Server state resets and rollbacks (server-misbehaviour-and-client-resilience)
- [ ] C50. Writes not immediately visible: read-after-write inconsistency (server-misbehaviour-and-client-resilience)
- [ ] C51. Retry policy missing for must-succeed work, or tight loops for never-succeed work (networking-offline-reconnect-rate-limits)
- [ ] C52. The sync loop silently stalls or dies (networking-offline-reconnect-rate-limits)
- [ ] C53. Catch-up after sleep or long offline loses or garbles history (networking-offline-reconnect-rate-limits)
- [ ] C54. Offline send queue loses, duplicates, reorders or mis-reports messages (networking-offline-reconnect-rate-limits)
- [ ] C55. Probes and parallel connections with server-side side effects (two consumers of one device's stream) (networking-offline-reconnect-rate-limits)
- [ ] C56. Credentials or store keys unreadable or lost in OS secure storage: 'Unable to restore session', spontaneous logout (auth-session-login-logout-tokens)
- [ ] C57. Refresh-token rotation races reuse a consumed refresh token, killing the session (auth-session-login-logout-tokens)
- [ ] C58. Transient failures treated as authentication failures; startup needs network for OIDC metadata, causing forced logout (auth-session-login-logout-tokens)
- [ ] C59. Destructive auto-recovery wipes local data and keys on auth or storage errors (auth-session-login-logout-tokens)
- [ ] C60. Message authenticity: unauthenticated key sources and unknown senders (security-privacy)
- [ ] C61. Untrusted markup and file names not handled safely (security-privacy)
- [ ] C62. Plaintext sent into encrypted rooms when encryption state is unknown or lost (security-privacy)
- [ ] C63. Secrets leak into logs, error messages, URLs and debug output (security-privacy)
- [ ] C64. A malicious or faulty homeserver can weaken E2EE guarantees (security-privacy)
- [ ] C65. Hygiene of hand-written crypto code (security-privacy)
- [ ] C66. Local secrets survive logout and uninstall; logout is non-atomic (security-privacy)
- [ ] C67. Cross-signing bootstrap and reset are non-atomic and non-resumable (e2ee-verification-cross-signing)
- [ ] C68. Verification reports success but the device stays unverified (e2ee-verification-cross-signing)
- [ ] C69. Unverified-device policy breaks or silently drops sends (e2ee-verification-cross-signing)
- [ ] C70. Security properties of verification and key acceptance (e2ee-verification-cross-signing)
- [ ] C71. Secret storage and backup configuration drift out of sync (e2ee-key-backup-recovery-secret-storage)
- [ ] C72. Backup work blocks or freezes the app on large accounts (e2ee-key-backup-recovery-secret-storage)
- [ ] C73. Backups created, replaced or deleted unexpectedly, losing history (e2ee-key-backup-recovery-secret-storage)
- [ ] C74. PERF-02 Decryption storms: decrypting everything, on the wrong thread, with per-event store I/O and retry loops (performance-latency-cpu)
- [ ] C75. PERF-03 Request storms and feedback loops burn CPU, battery and server (performance-latency-cpu)
- [ ] C76. PERF-01 Whole-state snapshot persistence freezes the UI and spikes memory (stop-the-world saves) (performance-latency-cpu)
- [ ] C77. MEM-01 Resident memory proportional to the whole account (rooms, members, receipts, events) (memory-and-resource-usage)
- [ ] C78. MEM-02 Timeline and media work proportional to loaded history, not to what is visible (voice messages, images) (memory-and-resource-usage)
- [ ] C79. MEM-08 Disk-full and quota exhaustion treated as fatal, silent or destructive (memory-and-resource-usage)
- [ ] C80. MEM-04 Notification process leaks per event until killed, silently dropping notifications (memory-and-resource-usage)
- [ ] C81. STARTUP-04 Startup hangs forever with no progress, error or escape (startup-and-initial-sync)
- [ ] C82. STARTUP-01 Initial sync as one huge, non-resumable response with total-duration timeouts (startup-and-initial-sync)
- [ ] C83. STARTUP-02 Cold launch does O(account) work before the first useful frame (startup-and-initial-sync)
- [ ] C84. STARTUP-08 Long, blocking, non-resumable migrations at launch (startup-and-initial-sync)
- [ ] C85. Local room state diverges from server state (members, power levels, join rules) with no per-room resync (rooms-membership-invites-spaces-dms)
- [ ] C86. Missing critical state makes the client send plaintext into an encrypted room (rooms-membership-invites-spaces-dms)
- [ ] C87. List maintained by incremental event listeners misses triggers ('needs an extra message' to reorder or highlight) (room-list-ordering-and-filtering)
- [ ] C88. One bad room or exception empties or freezes the whole list (or sync) (room-list-ordering-and-filtering)
- [ ] C89. Thread messages dropped, invisible or stale (relations-edits-replies-reactions-threads)
- [ ] C90. Redactions not propagated through derived views (relations-edits-replies-reactions-threads)
- [ ] C91. MEDIA-02 Uploads outside the durable send queue: lost, stuck, uncancellable, timed out by duration (media-attachments-thumbnails)
- [ ] C92. MEDIA-04 Authenticated media migration broken by multiple URL-construction paths (media-attachments-thumbnails)
- [ ] C93. MEDIA-01 Untrusted media metadata crashes clients or breaks layout (media-attachments-thumbnails)
- [ ] C94. MEDIA-06 Media send path decides encryption separately, sending plaintext into encrypted rooms (media-attachments-thumbnails)
- [ ] C95. SEARCH-01 Separate, fragile local index for encrypted search (initialisation, keys, locks, corruption, crashes) (search)
- [ ] C96. SEARCH-02 Incomplete index coverage: crawler stalls, depends on backup keys, UI doesn't say (search)
- [ ] C97. RENDER-01 Poison events: one malformed or unusual event crashes the room or the app (rendering-formatting-text-html-markdown-emoji)
- [ ] C98. RENDER-02 User content fed into template, regex or Markdown engines that re-scan it (rendering-formatting-text-html-markdown-emoji)
- [ ] C99. DESKTOP-01 OS secret-store failures treated as 'no secret', destroying or orphaning the session (desktop-native-integration-ui-ux)
- [ ] C100. DESKTOP-02 Single-instance and cross-process ownership locks that hang, race or corrupt (desktop-native-integration-ui-ux)
- [ ] C101. DESKTOP-12 Credentials and crypto state split by updates, reinstalls, data clearing or device transfer (desktop-native-integration-ui-ux)
- [ ] C102. I18N-02 Custom-rendered timeline and controls invisible or noisy to screen readers (accessibility-i18n-input)
- [ ] C103. I18N-01 IME composition broken by composer logic (CJK, Hangul, pinyin, dead keys, accent picker) (accessibility-i18n-input)
- [ ] C104. I18N-04 Localised strings that crash or break features, including notifications (accessibility-i18n-input)
- [ ] C105. I18N-09 Locale-sensitive string operations applied to protocol data (Turkish I) (accessibility-i18n-input)
- [ ] C106. Incoming call ring missed or late (voip-calls)

## Every failure mode and its invariant

All 333 failure modes by domain (critical and major first). Each line: severity, architectural or local, title, then the invariant Fabric must uphold. Details, evidence and regression tests are in the domain reports.

### notifications-missed-delayed-wrong

[failure-modes/notifications-missed-delayed-wrong.md](failure-modes/notifications-missed-delayed-wrong.md)

- **critical, architectural: Notifications driven by transient triggers instead of derived from synced state.** Visible notifications are a pure function of the persisted store (live events after a notification baseline, receipts, push rules, decryption results, durable delivered-ledger keyed by event ID); the sync owner recomputes the pending set after every committed batch and at startup; wake-ups only trigger recomputation
- **critical, architectural: Background sync stops or latches with no recovery and no user signal.** Sync ownership is an explicit state machine with total transitions; every error retries with bounded backoff; no failure state persists across restarts; per-event failure isolation; watchdog requires a successful sync within 2x long-poll timeout else posts a single 'notifications paused' notice withdrawn on recovery
- **critical, architectural: Two processes share sync and crypto: stale caches, wedged Olm sessions, lost to-device, refresh-token races.** One lease holder with a monotonically increasing fencing token checked inside every write transaction (crypto store, sync token, ledger, credentials); acquiring the lease drops all in-memory crypto/session/push-rule/credential caches; non-owner never sends to-device, encrypts, answers key requests or refreshes tokens; refreshed tokens committed before old discarded; invalid_grant re-reads store before logout
- **critical, architectural: Encrypted rooms: push decisions made by a server that cannot read the event; incomplete local push context.** Every event in an encrypted room is evaluated locally on decrypted cleartext with member count, own name, sender and room power levels and room version from the store; server push decisions and unread_notifications never used for E2EE rooms; missing context is fetched before evaluating
- **critical, architectural: Read receipts sent when the user did not actually see the message.** Receipts/fully_read sent only when main window key and on screen, session unlocked, user input within N s, and the row at least 50% visible for 1 s; the agent never originates receipts
- **major, architectural: Non-timeline triggers (invites, upgrades) never notify while EDUs do.** Evaluator consumes the normalised sync delta and explicitly handles timeline, invite_state (once per membership transition), knock and leave; ephemeral and account data never evaluated; invite notifications need no server fetch the invitee cannot make
- **major, architectural: Late room keys produce empty, generic or missing notifications that are never upgraded.** Undecryptable live events kept in a pending-decryption set; on key arrival decrypt, evaluate, post if still unread and inside catch-up window, replacing any placeholder in place with the same identifier; placeholders never say 'unable to decrypt'; network errors retry rather than fall back
- **major, architectural: Push rule evaluation diverges from the spec and from the server; server default rule quirks.** One pure total evaluator shared by app and agent, tested against spec examples; unknown conditions don't match; malformed rules skipped and logged; missing predefined rule IDs filled from spec defaults; divergent predefined actions reported; rule changes in a batch applied before that batch's events; settings write only spec-defined changes
- **major, architectural: Notifications not withdrawn when read on another device.** Each posted notification is indexed by (room, thread, event, order, posting bundle); when own m.read/m.read.private/m.fully_read from any device covers it, room marked read, event redacted or user leaves, it is withdrawn by the posting bundle within one sync batch
- **major, architectural: Re-notifying for old or already-read events (notify-once violated).** Notify only for events whose live-sync position is after the account notification baseline (set at login, never reset), checked against the durable delivered-ledger; pagination/context/event/search/relation/backup events never notify, except pending live events that finally decrypt
- **major, architectural: Duplicate notifications from two pipelines or processes.** Exactly one component posts to the OS using identifiers derived from (account, event) or (account, room, thread); ledger write commits before post; posts are idempotent; crash causes at most a same-identifier replace
- **major, local: Wrong sound: everything noisy after one mention, or mentions silent.** Each post's sound equals the sound tweak evaluated for that event alone; replacing a grouped notification for a quiet event is silent; at most one sound per sync batch
- **major, architectural: Sleep and catch-up: replay floods, sound storms, stale notifications, no catch-up, gaps never evaluated.** On resume fetch full delta; back-paginate limited rooms (bounded) to last processed position before evaluating; apply receipts/redactions/memberships first; nothing posted for events covered by own receipts; at most K posts plus one summary per room; one sound per batch; nothing older than the window posted individually
- **major, local: Remote push registration drift (checklist for future APNs).** If APNs added, pushers reconciled every launch (one per device, removed on logout, replaced on token change); pushes only wake the derivation
- **major, architectural: Notifications silently disabled by settings, migrations, global master rule or OS permissions.** Effective notification state computed from master rule, local per-device setting, OS authorisation per posting bundle and login-item registration; banner names any cause of off/degraded; migrations never change settings; per-device switches never write global rules
- **major, architectural: Background notification process memory and CPU scale with account size.** Agent RSS bounded and independent of joined room count (loads state only for rooms in the current delta, lazy members); idle CPU near zero with long-poll timeout >= 30 s and no sub-minute idle timers; no growth after 10k notifications
- **major, local: Redactions and edits not reflected in posted notifications.** Redaction withdraws or blanks the notification within one sync; redacted-before-evaluation events never notify; edits never create new notifications unless push rules require and update in place
- **minor, architectural: Notification click opens the wrong place or a stale timeline.** Agent commits the event before posting; clicking opens Fabric at the event even on cold launch with no network, rendering from the store; deep link queued until store open
- **minor, local: Thread notifications misrouted or doubled.** Notification identity and grouping include thread; quick reply sends m.thread relation; thread subscription rules evaluated
- **minor, local: Notification shown for the room being read, or hidden when backgrounded.** Suppress only if window key, room and thread visible, scrolled to bottom, user active; otherwise post

### e2ee-multi-process-and-store-integrity

[failure-modes/e2ee-multi-process-and-store-integrity.md](failure-modes/e2ee-multi-process-and-store-integrity.md)

- **critical, architectural: Store-encryption key in the OS keychain lost, locked or overwritten.** Keychain reads return present(key), absent or unavailable(OSStatus); only confirmed absent plus absent store means no session; unavailable never overwrites, deletes or recreates the item or wipes the store (locked state, retry on unlock/user action, same in app and agent); items namespaced by account and channel, ThisDeviceOnly and non-synchronisable, deleted only on explicit logout.
- **critical, architectural: Schema migrations corrupt or brick the store.** Explicit integer schema version; numbered, transactional, idempotent migrations run only from known versions with an explicit initialised marker; refuse to open newer schemas without writing; fixtures for every released schema tested on every path; standard SQL tested against macOS system SQLite compile options; long migrations show progress and resume.
- **critical, architectural: Several processes mutate crypto state concurrently.** Exactly one process holds the crypto-owner role; only it encrypts, decrypts Olm, changes OTKs, device tracking, outbound sessions or sync position, each as a read-modify-write inside a single SQLite write transaction; non-owners only read committed data and submit work via a durable request queue.
- **critical, architectural: Credentials survive while the crypto store is lost, so the device gets new identity keys.** Credentials and crypto store are one unit: tokens and device ID stored sealed inside the account store, which records its (user, device); a missing or unreadable store with other session traces never yields a new Olm account for that device ID (log in as a new device instead); store in Application Support, never Caches/tmp; logout deletes it; login refuses a store bound to another device.
- **critical, architectural: Ratchet state and sync position not persisted atomically and durably.** Crypto DB in WAL with synchronous=FULL; a sync response's crypto effects and new position commit together; encryption plus outbox enqueue in one transaction with nothing leaving before commit; destructive multi-step operations (logout, reset) journaled with idempotent steps resumed at launch.
- **critical, architectural: Lease-based cross-process locks fail under suspension and drop.** Ownership uses a kernel-released OS lock (flock/fcntl), never wall-clock leases; ownership changes only by voluntary release or holder death (a live holder is never displaced by timeout); a monotonic fencing generation in the DB is compared in every owner write transaction; lock scope covers request construction, network call and response commit.
- **critical, architectural: Two sync consumers or two app instances run for one device.** The owner lock guarantees a single sync loop per account device across all copies of Fabric.app, debug/release builds and app plus agent; a second instance attaches as non-owner or activates the first and exits; updates stop the old agent, the lock records the build version, and no process writes to a store migrated by a newer build.
- **critical, architectural: A restored, copied or transferred store rolls back Olm state.** Store holds a random instance ID and monotonic write counter mirrored in a ThisDeviceOnly non-synchronisable Keychain item; on open, a counter behind the Keychain copy or a mismatched instance ID marks the store untrusted for Olm (read-only history, log in as a new device, recover from backup); store excluded from iCloud and synced folders.
- **critical, architectural: In-memory caches go stale after another process writes.** Caches of persisted state are keyed by the DB change counter (PRAGMA data_version or a generation row) checked at each transaction start; crypto secrets are not cached across transactions at all.
- **critical, architectural: App keeps running with a broken crypto store, or treats transient errors as permanent.** Store errors are typed: transient (retry with backoff, never recorded as a decryption or send outcome) vs fatal (stop sync and encrypted sends, show recovery); an encrypted send never proceeds if key distribution failed.
- **major, architectural: SQLite BUSY errors and lock contention desynchronise state or freeze the app.** One writer connection per process owned by a writer actor using BEGIN IMMEDIATE with busy_timeout; readers on separate WAL-snapshot connections; cross-process exclusivity from the owner lock so writer BUSY is a fault signal; no write transaction awaits network or another lock; long jobs chunked under a time budget; in-memory views rebuilt from committed state on write errors.
- **major, architectural: Effects produced by the background process are invisible to the app.** Everything the agent learns or does is committed to the shared store (no agent-only state); commits bump a change counter and post a Darwin notification; the app refreshes on that and on activation via its normal change feed; agent-sent events use the same outbox and ordering rules.
- **major, architectural: One undecodable stored value corrupts or stalls everything.** Persisted values round-trip losslessly: open-set enums carry an unknown(String)/raw-JSON case serialised verbatim; batch decoding returns per-item results that preserve positions; original event JSON stored beside decoded forms.
- **major, local: Background process leaks memory or misses its budget.** The agent has test-enforced budgets: RSS under a ceiling after 24 h simulated traffic with no upward trend, near-zero idle CPU on long-poll, no retain cycles in objects recreated on handover.

### sync-correctness-and-state

[failure-modes/sync-correctness-and-state.md](failure-modes/sync-correctness-and-state.md)

- **critical, architectural: Sync loop dies or stalls silently.** Supervisor never lets sync terminate while session valid; every failure is a classified retry; last-successful-sync published to UI and logs; watchdog restarts after 2x long-poll without completion; no handlers under the sync write lock.
- **critical, architectural: Lazy-loaded membership stale after gaps; Synapse behaviour encoded as protocol.** Megolm recipient set never derived from a lazy subset; rooms track members-complete-as-of-position; any later gap invalidates it and encrypted send refreshes membership first.
- **critical, architectural: Sync position persisted separately from the data it acknowledges.** New position token and every durable effect of that response (events, state, account data, receipts, to-device, Olm/Megolm changes) commit in one SQLite transaction; token read only from that DB; redelivery is idempotent.
- **critical, architectural: More than one consumer acknowledging the same device's sync stream.** At most one request able to ack the device's streams is in flight across all Fabric processes; handover only between requests; tokens tagged with issuing protocol/endpoint and never cross-used.
- **critical, architectural: Sync responses applied non-atomically or on the UI thread.** One response = one background transaction; UI sees a new immutable snapshot only after commit; item-level constraint issues handled inside the transaction; no JSON/DB work on the main thread.
- **critical, architectural: Gap detection trusts the limited flag or a wrong heuristic.** Contiguity is proven by event-ID overlap or matching recorded token, never assumed; own/local events never count as evidence.
- **critical, local: Account data whole-object writes clobber newer server state.** Single account-data RMW helper: requires latest value, refuses to write if current value undecodable, minimal merge preserving unknown keys verbatim, re-read after write.
- **major, architectural: Sliding sync session and position semantics.** One abstract sync contract regardless of protocol: ordered batches, durable position, explicit gaps, explicit connection reset that keeps local data and resubscribes the visible room; responses deduplicated by position.
- **major, architectural: Room state derived by replaying timeline state events.** State map keyed by (type,state_key) replaced from authoritative sources (state_after or contiguous batches in stream order); per-member/room values are pure functions of it; explicit full-state resync exists.
- **major, architectural: Limited (gappy) sync handled by clearing or reloading the timeline.** A limited sync never deletes stored events, local echoes or the scroll anchor; it appends the batch and records a gap with prev_batch, filled lazily.
- **major, architectural: Derived summaries (previews, latest event) drift from the store.** Every summary is a function of the store recomputed in the same transaction that changes its inputs; no lossy fan-out in derivation.
- **major, architectural: Sync retry storms and busy loops.** Minimum interval between non-advancing requests even on 200; exponential backoff with jitter; capped identical retries then degraded processing with quarantine; batch processing bounded/resumable.
- **major, architectural: Room membership lifecycle transitions leave stale per-room data.** Per-room local data carries a membership epoch; new epoch never reads previous-epoch caches without revalidation; multi-section membership resolved by highest stream position.
- **major, local: Initial or catch-up sync never completes for large accounts.** Inactivity timeout not total timeout; 502/503/504 on sync are transient and retried with same since; streamed decode; small initial-sync filter.

### storage-cache-migrations-data-loss

[failure-modes/storage-cache-migrations-data-loss.md](failure-modes/storage-cache-migrations-data-loss.md)

- **critical, architectural: No self-healing: 'clear cache and reload' is the universal fix.** Detectable inconsistencies (missing create, member count mismatch, unknown encryption, duplicate IDs, name disagreeing with the summary) trigger automatic per-room resync (/state plus latest chunk, atomic replace with a gap). Manual 'Repair room'. Global wipe never required. Immutable snapshots.
- **critical, architectural: Schema migrations slow with no feedback, block launch, half-applied, can't downgrade.** Numbered transactional idempotent migrations off the main thread with progress UI. Fixture DBs from every released schema tested in CI. Newer schema opens read-only, never wiped. Copy-on-migrate for risky changes.
- **critical, architectural: Sync persistence not atomic: the token advances without the data.** One SQLite transaction per sync response: state, timeline and gaps, account data, receipts, Olm/Megolm changes, key imports and next_batch. The token advances iff commit. Idempotent replay.
- **critical, architectural: Write failures (disk full, quota, I/O) silent or misinterpreted.** Typed write results. Failure aborts the transaction, stops sync advancing and raises a visible StorageHealth.degraded state. Absence only from explicit rows. Free-space checks before large operations.
- **critical, architectural: Multiple processes or tabs sharing one store: stale caches, leases expiring during suspension, 'database is locked', one process clearing another's data.** A single writer with a fenced lease: ownerGeneration stored in the DB and checked inside every BEGIN IMMEDIATE write transaction. Generation change invalidates all caches. Readers read-only. WAL plus busy_timeout. Only the owner does destructive cleanup.
- **critical, architectural: Monolithic cache blobs: size limits, failures to persist, slow startup.** A normalized relational schema with writes proportional to delta, no row over about 1 MB, startup reading only first-screen data, no global in-memory copy.
- **critical, architectural: Store encryption keys lost or inaccessible, making the whole store unreadable.** DB key in the data-protection keychain shared by app and agent. A key-check value in the DB distinguishes a wrong or missing key from corruption. Unavailable waits. Absent leads to re-login keeping the device, never a wipe. Key created before DB.
- **critical, architectural: Recovery UX that wipes data on error.** Non-destructive options first (retry, read-only, export keys, send logs). Destructive actions need typed confirmation, are never default and never on dismissal. Export keys or confirm backup before any wipe.
- **major, architectural: Unbounded growth of database, WAL and media cache; performance degrades over time.** Storage budgets per class (state and crypto permanent, timeline last N chunks with re-pagination, media size-capped LRU). Periodic checkpoint and incremental vacuum by the owner process. synchronous FULL for crypto, NORMAL for caches. Day-365 performance within 10% of day-1.
- **major, architectural: Derived indexes (search, summaries, space graph) corrupt or inconsistent and not rebuildable.** Canonical tables are the only truth. Every derived structure records its source version and can be verified and rebuilt in the background. Corruption degrades only its feature.
- **major, architectural: In-process concurrency: in-memory and on-disk divergence, racing writers, lock poisoning.** One serial writer actor per database. Immutable values published post-commit. Swift 6 strict concurrency with no shared mutable references.

### message-sending-local-echo-retries

[failure-modes/message-sending-local-echo-retries.md](failure-modes/message-sending-local-echo-retries.md)

- **critical, architectural: Encryption prerequisites block or wedge sending.** Local echo never waits on crypto; per-room worker runs prerequisites as timed, retried, cancellable, persisted steps; slow servers affect only their recipients (skipped and retried later), never the room or other rooms.
- **critical, architectural: Outgoing messages not durable from the moment of send.** Pressing send synchronously commits an outgoing record (room, txnId, content, relation, order, state) to SQLite before any feedback; everything reads from it; only confirmed success or explicit cancel removes it.
- **critical, architectural: Media sends not queued, not resumable, or sent to the wrong room.** Media message = one outgoing record with persisted, individually retried, resumable steps (stage file, thumbnail, encrypt, upload thumb, upload file, send); target room captured at creation; cancellation atomic.
- **critical, architectural: Encrypted pending events coupled to crypto state.** Only the sync/crypto owner encrypts and sends; plaintext stored for pending items and echo rendered from it; encryption after catch-up and after the session's key share to current recipients succeeded; ciphertext+txnId persisted before first attempt.
- **critical, architectural: Sending into a room whose state is not yet synced.** Membership/encryption-changing operations resolve only when observed in store; send worker waits for own join, current m.room.encryption and complete membership before encrypting.
- **major, architectural: Dependent operations on pending events (edit, react, redact, reply).** Edits/reactions/redactions/replies/pins are queued records; targets referenced by TransactionID until EventID known; editing queued content rewrites in place; redacting queued cancels; synthetic cached events built with typed serializers.
- **major, architectural: Non-idempotent retries: duplicate messages.** TxnId generated once with the record, persisted, reused for all retries across restarts with byte-identical ciphertext; fresh txnId per distinct request; intent-level dedup and one-frame local echo.
- **major, architectural: Failed sends hard to see and easy to forget.** Typed persistent outgoing state with typed reason; room summary exposes has-failed-outgoing (room list, Dock badge); global failed list; 'sent' only after event ID.
- **major, architectural: Sent-but-not-echoed: reconciliation only by remote echo with transaction ID.** Outgoing item keeps TransactionID identity; event_id from /send stored atomically; reconciliation by event_id then txn id from any source; sent-but-unmatched stays visible as sent and moves to server position if paginated in.
- **major, local: Wrong retry policy per error class.** One classifier (transport/status/errcode -> transient, rateLimited(retryAfter), permanent(reason), auth); unknown 5xx incl. 52x and unparseable bodies transient; 429 honoured with cap while queue stays blocked; permanent keeps position and needs user action.
- **major, architectural: Order of queued messages violated on failure or retry.** One ordered queue per room, strictly head-first, one in flight; failed head blocks until retried or removed (no skip); media upload is a step of its item keeping position; display order equals queue order.
- **major, architectural: Local echo slow because it waits on other work.** Outgoing insert uses a small write not queued behind sync batches; echo rendered from it within one frame (16 ms target, 100 ms hard, signposted); media echo uses local file and local thumbnail.
- **major, architectural: Sending from secondary processes (notification replies, share extensions).** Secondary processes never call send endpoints; they enqueue full-context outgoing records under the cross-process lock and wake the owner, which sends in queue order after its pending sync data.
- **minor, local: Composer drafts lost.** Per-room/thread drafts incl. reply/edit context persisted on change (debounced) and restored; composer-to-body serialization lossless by round-trip tests.

### e2ee-unable-to-decrypt

[failure-modes/e2ee-unable-to-decrypt.md](failure-modes/e2ee-unable-to-decrypt.md)

- **critical, architectural: One-time keys desynchronise between client and server.** OTKs and fallback keys move through persisted states (generated, uploading, published, consumed); private halves commit before the upload is built and retries resend exactly the stored keys; 'already exists' with identical content is success, with different content is a fault that stops uploads and reloads; server count is Optional and read only from complete sync responses; pre-key messages processed before generating; private keys deleted only after the inbound session commits; old fallback kept until replacement published plus grace.
- **critical, architectural: Olm sessions wedge (ratchet forks or rolls back) and unwedging is incomplete.** Every Olm encrypt/decrypt is a read-modify-write inside one write transaction held by the single crypto owner (no stale cached copies); advanced session state commits (WAL, synchronous=FULL) before ciphertext is released or plaintext acted on; an undecryptable Olm message triggers a new session plus m.dummy even with no prior session, and all active outbound Megolm sessions are re-shared to that device (rate-limited); rolled-back or cloned stores are never used for Olm.
- **critical, architectural: Sender encrypts for a stale set of recipients (membership and device-list lag).** Before sharing a room key the recipient set is authoritative: Fabric's own membership changes are applied locally immediately; every dirty or never-queried user has a completed /keys/query (bounded wait, else visible send failure); any sync-continuity loss marks all tracked device lists dirty; device lists of encrypted-room members are re-validated past a maximum age before sending; sessions rotate on leave/device removal.
- **critical, architectural: Outgoing key distribution is fire-and-forget (room event sent without its keys).** Key distribution is a durable outbox: per (outbound session, recipient device) share state enum (pending, sent(index), withheld(code)) committed with the encryption; the room event is sent only after every recipient's share is sent or withheld; to-device retries with backoff and a persisted per-batch txn ID; failures are visible send failures; local echoes never go through the decryptor.
- **critical, architectural: Incoming to-device messages acknowledged before they are durably processed.** A to-device batch's full effects and the new to-device position commit in one SQLite transaction or not at all; to-device events are processed strictly sequentially in server order; processing never awaits the network (unresolved events go to a durable pending inbox in the same transaction); exactly one sync consumer per device across all processes; re-delivery is idempotent.
- **critical, architectural: A second process reuses a Megolm outbound session (duplicate message index).** Only the current crypto owner encrypts; any other component enqueues plaintext into a durable outbox drained by the owner; the outbound session's next index is advanced and committed before ciphertext leaves; receiver replay detection keys on (session, index) and records (event_id, origin_server_ts) so re-delivery and edits are never replays.
- **major, architectural: History not decryptable on new devices or for invitees; expected UTDs shown as errors.** Every UTD carries a computed reason enum (keyNotYetReceived, sentBeforeThisDevice, sentBeforeJoin, withheld(code), backupAvailableNotYetFetched, sessionKnownButRatchetedPastIndex, olmChannelBroken, unknown); expected reasons render as compact non-error rows; with a backup key, missing or too-ratcheted sessions are fetched on demand (visible room first) and in a background full restore; history-sharing keys accepted only per protocol rules from the inviter.
- **major, architectural: Late keys never trigger re-decryption everywhere the event is shown.** Decryption state lives in the store: a persistent UTD index keyed by (room, session_id) with a reason enum; key insertion and UTD-index lookup happen in one transaction; any key arrival from any source (including another process via the shared store) re-decrypts indexed events in one place and publishes through one change feed observed by timeline, room list, threads, pinned, focused timelines, reply quotes, notifications and search; only definitive failures are recorded.
- **major, local: Withheld and 'verified devices only' handling bugs.** Per (outbound session, recipient device) share state enum; a policy change re-evaluates active sessions and shares at the current index to newly allowed devices or rotates; withheld notices stored per (session, sender device) update existing UTD reasons immediately; verification traffic never depends on sharing policy.
- **major, architectural: Decryption and to-device backlogs freeze the app.** Decrypted payloads are persisted (sealed at rest) so cold start performs zero Megolm decryptions for already-decrypted events; decryption is a prioritised, batched background queue (visible room first) with coalesced UI updates; to-device stays serial but duplicate key requests/cancellations are coalesced before processing; outgoing key requests only when backup cannot help, rate-limited, deduplicated and cancelled on arrival.
- **major, local: Wrong decryption context for threads, edits, relations and redactions.** Decryption takes the room ID from the container the event came from as a typed RoomId (a body room_id must match or the event is rejected); bundled aggregations, thread summaries and edits use the same pipeline and UTD index; redacted is a distinct state that never enters the decryptor.
- **major, architectural: Strict or lossy parsing makes valid ciphertext undecryptable.** Signatures and MACs are verified over the raw received JSON (canonical JSON minus signatures/unsigned), never over a re-encoded Codable model; signed/forwarded objects keep unknown fields verbatim; canonical JSON and UTF-8 byte-identical to the reference; lenient decoding for optional/non-security fields, strict for security fields; one bad item never fails its batch; the store refuses newer schemas.
- **major, architectural: Remote-server failures during key claim or query treated as permanent (or retried in storms).** Per remote device, claim/query outcome is an enum (ok, noKeysAvailable, transientFailure); transient failures (timeouts, 5xx, failures map) keep the device pending in the outbox and retry with backoff and on the next send; claims/queries are batched under a time budget; per-user retry budgets bound request rate and idle CPU.
- **major, architectural: UTDs are undiagnosable (no correlation, no sender-side records).** Every outgoing to-device carries org.matrix.msgid; every send/receive logs ID, type, hashed peer device and outcome; every Megolm share logs session_id, index and hashed recipients; every UTD logs session_id, sender device and reason; a per-message 'why' panel shows the reason; logs never contain plaintext, keys or tokens.
- **major, architectural: Sync-implementation switches and connection resets drop to-device and device-list state.** Sync positions are distinct types per (account, device, implementation, connection) so one implementation's token cannot be passed to another; any discontinuity runs a single 'continuity lost' path that marks all tracked device lists dirty and never reuses to-device positions; room sync and to-device processing are separate loops but only one process runs the to-device loop.

### unread-counts-badges-receipts

[failure-modes/unread-counts-badges-receipts.md](failure-modes/unread-counts-badges-receipts.md)

- **critical, architectural: Server-computed counts trusted though wrong for E2EE and buggy in Synapse.** All counts and aggregates computed locally from stored events, receipts and locally evaluated push rules on decrypted content; server counts never used for E2EE rooms and never override local values
- **critical, architectural: No persisted event order, so receipts are ambiguous.** Every stored event has a persisted room-local order key consistent with server order plus gap markers; receipts resolve to positions (stored unresolved until event known); effective receipt per (user, type, thread) never decreases
- **major, architectural: Thread assignment and threaded receipts produce stuck unreads.** Each stored event assigned exactly one thread at storage (relations inherit target's thread, roots in main); receipts stored per (user, type, thread); unthreaded receipts cover all threads; room unread = union; mark-read sends one unthreaded receipt at newest event
- **major, architectural: Each feature has its own definition of 'unread'.** One classification function for counting-toward-unread and one push evaluator used by room list, counts, notifications and receipts; mark-read targets the newest event regardless of type
- **major, architectural: Several aggregation engines produce contradictory badges.** All aggregates computed from one snapshot of per-room states produced in the same transaction; each aggregate has a written formula tested as a property
- **major, architectural: Receipts lost offline, rejected, or sent with the wrong type.** Receipts and read markers go through a durable outbox keyed by (room, thread, type), coalesced to newest, locally echoed, retried until accepted or definitively rejected, flushed by the sync owner; type from setting at read time; never behind current position
- **major, architectural: Receipts and counts not committed atomically with the sync token.** Each sync response (timeline, state, all receipt types, account data, to-device results) and next_batch commit in one SQLite transaction under the lease fencing token; counts recomputable and identical after restart
- **major, architectural: Receipt and unread processing is slow and floods the UI.** Receipt ingestion and count derivation off the main actor, O(changes), publishing only on derived value change; others' receipts stored compactly and resolved for visible rows only
- **major, architectural: Gappy syncs treated as complete history.** Gap between receipt and newest event makes the count a flagged lower bound, never exact and never decreased because of the gap; bounded background back-pagination fills gaps then counts become exact and gap mentions evaluated
- **major, architectural: Decryption changes not propagated to counts.** Counts recomputed on any input change (event, decryption, receipt, redaction, membership, push rules); UTDs count as unread but not notification/highlight until decrypted
- **minor, local: Read marker (m.fully_read) and receipt confusion; markers jump or vanish.** fully_read advances only when the user scrolls past while active, never backwards, independent of receipts; jumping never discards the live end
- **minor, local: Room lifecycle (upgrades, leaves, ignored users) leaves phantom counts.** Counts exclude left rooms, ignored-user invites and hidden rooms; marking successor read clears predecessor; per-room settings carried over on upgrade
- **minor, local: Manual mark-as-unread flag conflicts with computed unread.** m.marked_unread stored separately, shown only when set, cleared when any device sends an unthreaded receipt

### timeline-ordering-gaps-pagination-scroll

[failure-modes/timeline-ordering-gaps-pagination-scroll.md](failure-modes/timeline-ordering-gaps-pagination-scroll.md)

- **critical, architectural: Gaps not represented end to end, so blocks of history silently vanish.** A gap is a first-class item in every layer to the view model; no layer emits a contiguous sequence spanning a gap; cached events beyond a gap display immediately with a gap row.
- **critical, architectural: Overlapping results spliced in the wrong place: mangled order.** Each event ID at most once per room store and each slot one event (DB constraints + tests); merging removes overlapping events and reinserts the batch in server order at the gap it fills.
- **major, architectural: Scroll position jumps when content changes size.** Scroll position is an anchor (item ID + intra-item offset); changes above the anchor preserve its on-screen position; every item has a stable estimated height before content loads; live-edge pinning is an explicit mode.
- **major, architectural: Jump to event, permalinks and read-marker jumps land wrong or blank.** Focused views are windows over the same per-room store and gap structure; /context results are stored chunks merged on proven overlap; anchor scrolling; failures shown inline with retry.
- **major, architectural: Duplicate timeline items and identity confusion.** Stable typed identities: EventID, TransactionID (linked to EventID keeping item identity), deterministic synthetic IDs for virtual items; UI diffs by identity, never index arithmetic across layers.
- **major, architectural: Pagination feedback loops and tight loops.** Single pagination controller with per-direction state, one request per direction, required progress between requests, budget until next user scroll; layout callbacks never issue requests.
- **major, architectural: Memory growth and crashes from unbounded timelines.** In-memory timeline is a bounded window over SQLite; far items evicted and reloaded on demand; decoders/players released off-screen; per-room memory bounded regardless of scroll distance.
- **major, architectural: Wrong termination of pagination: false start of room, infinite pagination, repeated history.** Start of room only when end is absent or m.room.create is stored; empty chunk with end continues under budget with visible state; errors are retry-later; no-progress tokens stop with an error state.
- **major, architectural: In-flight pagination or loads applied after the timeline changed.** All mutations of a room timeline serialized through a per-room actor; async operations capture timeline generation and target gap token and are discarded if either changed.
- **major, architectural: Stale timeline shown as current.** Timeline view model carries the position it is current to and whether live edge was confirmed by a post-open sync; catching-up state until then; notification taps prioritize that room's sync.
- **major, architectural: Per-room timeline lifecycle stalls.** Per-room actors outlive views; open/close only change priorities; background work for off-screen rooms lower priority and cancellable; opening a room never waits on another room's queue.
- **major, architectural: Ordering by timestamp or arrival instead of a single server order.** Timeline order is server order merged via gap structure; origin_server_ts display-only and clamped; never used for ordering, dedup, unread or thread membership.
- **major, local: History around the join boundary missing.** On becoming joined, record a gap before the first received event and paginate into it on open until visibility boundary or room start; later-decryptable events re-render in place.
- **minor, local: Hidden and filtered events make scrollback slow or stuck.** Back-pagination continues until a target number of visible items or budget; server-side filters where possible; hidden runs collapsed into summary rows.

### server-misbehaviour-and-client-resilience

[failure-modes/server-misbehaviour-and-client-resilience.md](failure-modes/server-misbehaviour-and-client-resilience.md)

- **critical, architectural: Spec-optional fields treated as required; Synapse quirks treated as spec.** Response models generated from spec OpenAPI: non-required fields optional, absent collections empty, absent counters per spec semantics, null accepted; optional server behaviour requested explicitly.
- **critical, architectural: One malformed item poisons sync, a room or the store (strict decoding).** Two-level decoding: lenient envelope with per-element isolation; each element kept as raw JSON plus on-demand typed view; decode failure is a stored inert value, never fails the batch; invalid state content updates the state map as 'absent' per spec.
- **critical, architectural: Authentication edge cases surfacing from the server.** One single-flight token refresher under the sync-ownership lock; rotated refresh token persisted before use of new access token; soft_logout/network/5xx failures retried without wiping data; only confirmed invalid_grant logs out, keeping the store.
- **critical, architectural: Server state resets and rollbacks.** Security-relevant room properties monotonic (never send plaintext once encrypted); latest authoritative state replaces local state wholesale so recovery is automatic; anomaly-triggered full /state refresh.
- **critical, architectural: Writes not immediately visible: read-after-write inconsistency.** Mutations return a handle resolving when the effect is observed in the store; dependent operations await it; state changes have pending local echoes reconciled without clobbering edits.
- **major, architectural: Error responses misclassified; non-JSON and proxy errors.** One error type (transport, status, errcode, retry_after); classification never depends on body parse; 5xx/52x/unknown transient; 2xx wrong-shape transient for idempotent reads and logged as fault; 'offline' only for transport errors; every state has a retry path.
- **major, architectural: Rate limiting not honoured or not retried.** All requests via one scheduler honouring retry_after_ms/Retry-After, prioritizing visible-room work, retrying idempotent/txn-protected requests, reporting partial failures per item; per-server failures in keys responses retried for that server.
- **major, local: Federation lag, backfill gaps and /messages pathologies.** Pagination results never assumed complete: empty pages continue with budget, errors retry and never mark room start, unfilled gaps stay gaps with retry affordance, late backfill merges in place.
- **major, architectural: Sliding sync server and proxy defects.** Sync layer runs on classic /sync and SSS behind one contract chosen by capability, with lossless fallback (per-protocol positions, drained to-device continuity); full suite runs under both protocols.
- **major, local: Join-time inconsistency: partial state, soft-failed first messages, slow joins.** Join is a tracked operation with progress/timeout/retry; sends wait for own join observed; transient 403/5xx from membership endpoints just after join retried before surfacing; membership marked incomplete until a full member list fetch succeeds.
- **major, architectural: /sync semantic quirks a client must survive.** Idempotent inserts (no re-notify on duplicates); highest-position membership wins across sections; live-but-historic events don't notify; OTK uploads driven by /keys/upload counts; non-advancing positions back off and log fault; state from state_after when present.
- **major, architectural: Clock skew and timestamp trust.** Server durations are relative and converted with a monotonic clock; absolute server timestamps never compared with local wall clock for correctness; origin_server_ts display-only and clamped; clock-related TLS failures surfaced with backoff.
- **major, architectural: Duplicate data from the server breaking storage constraints.** Every ingestion write is an upsert by natural identity, duplicates collapsed before writing; constraints catch Fabric bugs (logged as faults) and never abort a batch over server data.
- **minor, local: Network transitions not detected; requests hang.** NWPathMonitor and wake notifications cancel in-flight long-polls and retry idempotent requests immediately with reset backoff; inactivity timeouts slightly above server timeout.

### networking-offline-reconnect-rate-limits

[failure-modes/networking-offline-reconnect-rate-limits.md](failure-modes/networking-offline-reconnect-rate-limits.md)

- **critical, architectural: Retry policy missing for must-succeed work, or tight loops for never-succeed work.** A persisted OutboundQueue for all non-sync operations, with txnId idempotency, per-operation policies, circuit breakers per server or user, rate-bounded background maintenance, and no re-issue when a response changes nothing.
- **critical, architectural: The sync loop silently stalls or dies.** A SyncSupervisor actor gives each request a hard deadline of timeout+15 s. Wake and NWPathMonitor changes cancel and restart the long-poll. Every error is classified and the loop always resumes with capped jittered backoff. lastSuccessfulSyncAt is watched, and the loop restarts with a fault log if stale while the network path is satisfied.
- **critical, architectural: Catch-up after sleep or long offline loses or garbles history.** limited always records a gap with prev_batch and never concatenates. M_UNKNOWN_POS or an invalid since triggers a store-preserving re-sync, keeps the UI, and refreshes device lists. Catch-up is applied in bounded batches with coalesced UI.
- **critical, architectural: Offline send queue loses, duplicates, reorders or mis-reports messages.** A per-room serial durable queue persisted before the echo shows. A failed head blocks the rest. One txnId per item. Encrypt at transmit time. Remote-echo matching by transaction_id.
- **critical, architectural: Probes and parallel connections with server-side side effects (two consumers of one device's stream).** Exactly one process consumes the device's sync stream (a fenced ownership lease). Capability detection only via /versions, /capabilities and OPTIONS. The new owner resumes from the committed since.
- **major, architectural: Rate limits handled per call site: 429 ignored, HTML 429, half-finished multi-step operations.** A single HomeserverClient applies 429 handling to every request (retry_after_ms, Retry-After, non-JSON bodies) with priority queues. Multi-step operations re-queue, never drop.
- **major, architectural: Busy loops, frequent wakeups and battery drain from reconnect or retry logic.** Idle budget: one long-poll per process, no timers under 1 minute, no third-party probes, backoff floor 1 s growing to at least 60 s, lease renewal only while working.
- **major, architectural: Error misclassification: local failures shown as offline, transport failures shown as other errors.** A closed MatrixRequestError enum (transport, http with errcode, retryAfter and softLogout, protocol, local) with fixed policies per case. Connectivity UI is driven only by transport errors and NWPathMonitor.
- **major, local: Network environment variance: proxies, TLS/ALPN, captive portals, VPN switches, LAN HTTP.** URLSession with the system proxy (PAC, SOCKS) and default TLS. Path changes trigger reconnect. http only for loopback or private ranges with a warning. URLError codes preserved.
- **major, local: Server-side delivery failures a client must detect and survive.** Tolerate missing optional fields and dropped or delayed to-device. Bounded idempotent key requests. Surface persistent errors after a threshold. Log request status and timing (no secrets) with signposts.
- **major, architectural: Initial or large syncs over slow, metered or captive links never complete.** Separate connect, time-to-first-byte and idle-read timeouts, unbounded total while bytes flow. Filtered, lazy-loaded initial sync persisting progress. 504/524 retried.
- **major, architectural: Startup and login blocked on network reachability or third-party hosts.** Zero blocking network I/O on launch. UI from the store, async network start, cached capabilities with TTL, no vendor hosts.

### auth-session-login-logout-tokens

[failure-modes/auth-session-login-logout-tokens.md](failure-modes/auth-session-login-logout-tokens.md)

- **critical, architectural: Credentials or store keys unreadable or lost in OS secure storage: 'Unable to restore session', spontaneous logout.** Secrets live in the data-protection keychain under a shared access group with AfterFirstUnlock. Reads return available, unavailable(reason) or absent. Unavailable keeps the session and retries on unlock or wake. Only absent secret plus absent store means logged out. A generation number is mirrored in the DB.
- **critical, architectural: Refresh-token rotation races reuse a consumed refresh token, killing the session.** A single TokenStore with a cross-process mutex allows at most one refresh in flight. Re-read the keychain before refreshing. Persist the new pair durably (keychain confirmed, generation bumped) before using it or releasing the lock. Requests carry the token generation. Proactive re-read and refresh on wake.
- **critical, architectural: Transient failures treated as authentication failures; startup needs network for OIDC metadata, causing forced logout.** A session ends only on a definitive statement (M_UNKNOWN_TOKEN soft_logout:false after a successful re-read and refresh attempt, or invalid_grant), and then goes to soft logout. Transport, 5xx, HTML and metadata failures keep the session. Issuer metadata is persisted. No blocking network I/O at startup.
- **critical, architectural: Destructive auto-recovery wipes local data and keys on auth or storage errors.** Never delete the crypto store, keys, tokens or cache automatically. Degraded states offer repair. Deletion needs explicit typed confirmation after a backup or export check and never fires on dismissal. Soft logout preserves everything.
- **major, local: OIDC/OAuth integration fragility: discovery, redirects, grant reuse, clock skew.** Use spec OAuth (/auth_metadata), treat the issuer as an opaque prefix, no openid scope or local-clock token validation (server Date with tolerance if needed), ASWebAuthenticationSession with a custom scheme, one exchange per state value, typed errors per stage.
- **major, local: Soft logout and re-authentication flows broken.** SessionState has a softLoggedOut(userId, deviceId) case. Stores stay open, all flows are offered, re-auth is constrained to the same user and device, and the crypto machine is reused.
- **major, local: Homeserver discovery and login-flow detection failures.** Spec discovery (optional .well-known, /versions validation, /login and /auth_metadata flows), typed per-step errors, at least 30 s cancelable timeouts, no hosts beyond the homeserver, identity server and issuer.
- **major, architectural: Post-login device setup incomplete and not retried.** A persisted DeviceBootstrap checklist (keys, OTKs, cross-signing, backup decision, agent registration, notification permission) is re-evaluated every launch and retried until done or declined.
- **major, architectural: Logout incomplete: stale state, other-account data shown, logout impossible while the server is down.** A Session object owns all per-account resources with ordered total teardown. Local logout always completes. Server /logout and pusher removal are queued. Weak-reference checks prove no leftovers.
- **major, local: User-interactive auth dead-ends (SSO/OIDC accounts, interrupted resets).** A generic resumable UIA state machine (password, SSO fallback, OAuth account management, email). Multi-step security operations are transactional with persisted progress.
- **major, architectural: Requests bypassing the central authenticated client (media, widgets, calls).** One HomeserverClient for every homeserver request (auth, refresh, retry, rate limit). Raw URLSession is private, and allow-listed unauthenticated endpoints only.
- **major, local: Tokens and secrets leak into logs, URLs or error UI.** Token types have redacted descriptions and can't be logged. Only the HTTP layer reads raw values, into the Authorization header and never URLs. Log-export tests grep for tokens.

### security-privacy

[failure-modes/security-privacy.md](failure-modes/security-privacy.md)

- **critical, architectural: Message authenticity: unauthenticated key sources and unknown senders.** Every inbound session records provenance (direct(senderDevice), forwardedFromOwnVerifiedDevice, backup, import, historyShare(inviter)) and per-message authenticity derives from it; forwarded keys only from own verified devices answering our requests, history keys only from the inviter per rules; Olm payload sender/recipient keys and IDs checked; MSC4147 sender device keys stored.
- **critical, architectural: Untrusted markup and file names not handled safely.** formatted_body parsed by one tolerant tokenizer into a typed rich-text tree limited to the spec allow-list, never handed to WebKit or NSAttributedString(html:); img only with mxc sources via authenticated media; allow-listed link schemes; reply fallbacks removed structurally; event file names reduced to safe leaf names (no separators, leading dots, control or bidi overrides) and saved via the save panel.
- **critical, architectural: Plaintext sent into encrypted rooms when encryption state is unknown or lost.** Room encryption state is an enum (unknown, unencrypted, encrypted(settings)); sends require a known state and unknown triggers a fetch-and-wait; once encrypted it is sticky in the store and later absence produces a warning and blocks plaintext; all content types share one send pipeline and decision.
- **critical, architectural: Secrets leak into logs, error messages, URLs and debug output.** Secret-bearing values are wrapper types whose description/debugDescription/mirror/log encoding redact; tokens only in Authorization headers; user-visible errors built from typed errors, never URLs or raw bodies; Export Logs scans for recovery-key-shaped strings and known secrets.
- **critical, architectural: A malicious or faulty homeserver can weaken E2EE guarantees.** Trust decisions rely on cryptographic identity: non-cross-signed devices of verified users are flagged and, per policy, excluded from sharing; encryption is sticky; invite-time key sharing only to cross-signed devices under history rules; the UI states which metadata is unencrypted.
- **critical, architectural: Hygiene of hand-written crypto code.** Secret material decoded and compared in constant time; public keys validated (reject all-zero/low-order Curve25519, wrong lengths); secret types never printable or Codable into logs and zeroised where possible; every primitive and protocol step checked against vodozemac vectors and live interop including vodozemac's strictness choices (padding, MAC truncation, skipped-key limits).
- **critical, architectural: Local secrets survive logout and uninstall; logout is non-atomic.** Logout is a journaled local operation completing without the network: wipe store, Keychain item, media cache, search index and delivered notifications, then server logout and device deletion retried from the journal; store and credentials are one unit so a reinstall never resumes a session from the Keychain alone.
- **major, architectural: Impersonation and spoofing in rendering.** DisplayName is a type carrying a disambiguation decision computed with UTS #39 confusable skeletons (MXID shown when ambiguous); timeline sender grouping decided from sender IDs including redacted/hidden items; links whose text looks like a different URL/domain show the target and confirm; unknown event types render neutrally, never as replies under another sender.
- **major, local: URL previews in encrypted rooms leak links to the homeserver.** A homeserver preview request is made only when encryption state is known unencrypted and previews are enabled; unknown or encrypted rooms never request (encrypted previews only from sender-supplied encrypted data); decision made in the media layer, not views.
- **major, local: Unwanted third-party connections and telemetry leak IP and metadata.** App and agent contact only the account's homeserver, configured identity endpoints and configured TURN; no analytics SDK, third-party probes or remote assets; all networking through one HTTPClient with an allow-list derived from account configuration; reachability via local NWPathMonitor.
- **major, architectural: Sensitive content copied into OS-managed stores.** Every hand-off of content to OS services (UserNotifications, Notification Center history, Spotlight, NSUserActivity, pasteboard, share sheet, crash reports) goes through one policy layer with per-account privacy levels and never shows spoiler/hidden content; delivered notifications removed when read anywhere or on logout; store excluded from iCloud and encrypted at rest.
- **minor, local: Read receipts, typing and other activity signals leak.** Public receipts and typing sent only on evidence of attention (key window, visible, recent input); 'send read receipts' off maps to m.read.private and, without server support, sends nothing rather than public receipts.

### e2ee-verification-cross-signing

[failure-modes/e2ee-verification-cross-signing.md](failure-modes/e2ee-verification-cross-signing.md)

- **critical, architectural: Cross-signing bootstrap and reset are non-atomic and non-resumable.** Bootstrap/reset is a persisted, resumable state machine committing its step before each network action; idempotent steps ordered so nothing is destroyed until the replacement is generated, sealed locally, uploaded and confirmed by read-back; UIA/OAuth steps have cancellation and timeouts returning to consistent states; publish failures retried until success; never store private cross-signing keys in 4S that differ from the published ones.
- **critical, architectural: Verification reports success but the device stays unverified.** A flow's terminal state reflects outcome: 'verified' only after the uploaded signature is visible in a subsequent /keys/query and, for self-verification, received secrets validate against the published public keys; intermediate states time out into typed failures; secret requests are idempotent upserts and never share a failure domain with verification state; devices lacking the self-signing key never act as verifiers; signature uploads and secret requests are durable retried jobs.
- **critical, architectural: Unverified-device policy breaks or silently drops sends.** Policy evaluation yields a typed outcome stored on the queued event (ok, withheldFrom(devices), blocked(reason, users)); blocked events stay in the ordered per-room queue with actions and are never dropped; followers wait in order; queue state visible in the room list.
- **critical, architectural: Security properties of verification and key acceptance.** SAS MACs cover exact key IDs and keys and a key is verified only if it equals the server-published key; secrets sent only to own devices cross-signed by the current self-signing key after explicit requests; forwarded keys only from own verified devices answering our requests and history bundles only from the inviter per rules; an unverified own device cannot verify another.
- **major, architectural: Trust shields are wrong or stale.** Per-message trust is a pure function of stored inputs (session provenance enum, sender device keys recorded at decryption incl. MSC4147, current trust graph); any input change triggers recomputation through the decryption change feed; room shields derive from current device lists and are invalidated by device-list updates; provenance upgrades only when a direct key connects to the stored session.
- **major, architectural: Verification protocol state machine is fragile (races, ordering, stale requests, cancellations).** Each flow (transaction_id/flow_id) is an explicit state machine with a full transition table: duplicates ignored, early ready buffered, spec tie-break for concurrent start, requests older than 10 min or 5 min in the future ignored, accepting device cancels others with m.accepted, only events with the flow's ID affect it, starting SAS always requires user action on both sides.
- **major, architectural: 'Verify this device' prompts computed from incomplete state.** Own identity status is an enum computed only after own /keys/query and 4S account data load (loading, noIdentity, thisDeviceUnverified(options), verified, identityChangedNeedsAction); no prompt in loading or noIdentity; available methods computed from loaded data at once.
- **major, local: Cross-client interoperability failures.** Advertise exactly implemented methods, negotiate the intersection, support SAS emoji and decimal and QR show/scan/reciprocate, tolerate duplicated and reordered to-device events, test against every available third-party peer.
- **major, local: Silent no-op and destructive secondary flows.** Every user-initiated security action ends in a visible terminal state within a bounded time, is covered by a UI test asserting it, and never removes existing trust without explicit confirmation naming what is lost.
- **major, architectural: Identity changes are not detected live.** Every user's master key is pinned on first sight; each /keys/query compares against the pin producing explicit states (pinned, changedUnacknowledged, verifiedThenChanged); own identity changes switch the app state immediately without restart; users can withdraw verification.
- **major, architectural: Verification depends on fragile transports (DM creation, encryption policy, first sync).** Own-device verification uses to-device only; in-room verification waits until the DM exists and the invite is confirmed in state; sharing policy never applies to verification events; verification offered only after the first sync that delivered to-device events.
- **major, local: Server-side cross-signing quirks the client must survive.** Every trust-changing upload is followed by a read-back /keys/query confirming expected state (mismatch is a typed failure); Fabric never supplies a device ID at login; device keys uploaded on every login path before the session is usable.
- **major, architectural: Device-list query storms and stale device lists in trust UI.** /keys/query only for dirty users, batched, coalesced with in-flight requests, per-user exponential backoff honouring failures, never holding locks across the request; tested budget of N idle queries per minute.
- **minor, local: Verification UI crashes and dead ends.** Verification UI handles missing camera, denied permission and malformed QR payloads, and attaches sheets to the frontmost relevant window.

### e2ee-key-backup-recovery-secret-storage

[failure-modes/e2ee-key-backup-recovery-secret-storage.md](failure-modes/e2ee-key-backup-recovery-secret-storage.md)

- **critical, architectural: Secret storage and backup configuration drift out of sync.** Account crypto configuration is one typed aggregate evaluated by one pure function into a verdict enum (consistent, secretEncryptedWithNonDefaultKey, crossSigningMissingFromSecretStorage, backupKeyMismatchesBackupVersion, publicKeysNotPublished, privateKeysMismatchPublished, ...); the UI projects the verdict, each verdict has one repair, recomputed after repair; never change the default key without re-encrypting all held secrets; never write 4S lacking cross-signing secrets; never delete a usable backup.
- **critical, architectural: Backup work blocks or freezes the app on large accounts.** Each session stores backedUpInVersion: BackupVersion?; a version change is an O(1) metadata write with no bulk row rewrites; uploads/downloads/imports/exports run as background chunked jobs under a per-transaction time budget with persisted progress and cancellation, never holding the writer across network I/O and yielding to sends; logs carry counts only; streaming bounded memory.
- **critical, architectural: Backups created, replaced or deleted unexpectedly, losing history.** New backup versions only by explicit user action after confirming server state in the same operation, never from login or verification; before replacing a usable backup, complete a full download or show the count of keys at risk and require confirmation; M_WRONG_ROOM_KEYS_VERSION means re-read, never create; cached state replaced atomically.
- **major, architectural: Recovery keys and passphrases rejected, or prompts loop.** Recovery keys/passphrases are validated against the specific key description (MAC per key ID) only after account data loads, with a result enum (valid, wrongKey, validButSecretsUseOtherKey, malformed); base58 encoding with 0x8B01 prefix, parity byte and whitespace normalisation and PBKDF2 derivation tested against spec vectors and independent generators.
- **major, architectural: Restore is all-or-nothing, non-resumable, or on-demand only.** Once a trusted backup key is held, a durable resumable background full download (newest first, paged) runs with persisted progress shown in settings; on-demand fetches for visible UTDs preempt, including when the local copy is ratcheted past the needed index; restore triggered on every path yielding the key.
- **major, architectural: Recovery and backup operations fail silently.** Every recovery/backup operation returns a typed result the UI must handle exhaustively; every operation has timeout and cancellation; no fire-and-forget calls in these flows.
- **major, architectural: Megolm key merge and provenance rules are wrong.** Inbound sessions merge by session ID: decryption capability from the lowest first-known-index copy; provenance tracked separately and upgraded to direct only when a direct key connects; a worse copy never replaces a better one.
- **major, architectural: Backup trust evaluation fails, silently disabling backup.** A backup is trusted iff signed by the trusted master key or a verified own device, or its public key matches a private key obtained from a trusted source; unknown/deleted-device signatures are ignored; key-match trust adds a master-key signature when possible; untrusted backups are a visible verdict with repair.
- **major, architectural: Keys never reach the backup.** Every inbound session stored (direct, forwarded, imported, migrated, received by the agent) is eligible for upload when backedUpInVersion differs from current; backup auto-enabled whenever a trusted key is held; pending-upload count observable; errors back off and surface past a threshold.
- **major, architectural: Logout, password change and key loss.** Logout computes keys at risk (backedUpInVersion not current) and requires confirmation or upload completion before wiping; backup and 4S keys independent of the password.
- **major, architectural: Keys from other implementations fail to import; one bad key fails the batch.** Each backed-up session is decrypted, decoded and validated independently with a per-session outcome enum and counts per reason; lenient for optional/mis-encoded non-security fields, strict for MAC/padding/key length exactly matching vodozemac; per-session failures surfaced on affected UTDs.
- **major, local: Dehydrated devices break other flows.** Dehydrated-device lifecycle steps live inside the identity state machine; their failure never blocks reset or login; rehydration prompts only after the key description loads.
- **minor, local: Manual key export and import fail on real data.** Export/import stream per session with bounded memory in the spec format and import through the same merge rules as live keys.

### performance-latency-cpu

[failure-modes/performance-latency-cpu.md](failure-modes/performance-latency-cpu.md)

- **critical, architectural: PERF-02 Decryption storms: decrypting everything, on the wrong thread, with per-event store I/O and retry loops.** Within a batch, to-device and room keys are applied before room events are decrypted; decryption runs off-main with an inbound-session LRU; eager decryption limited to notify-candidates newer than the read receipt and each room's latest displayable event; late keys trigger decryption via a session-id index, never scans or polling.
- **critical, architectural: PERF-03 Request storms and feedback loops burn CPU, battery and server.** All outbound requests pass one coordinator with per-key single-flight, per-class concurrency and rate budgets, negative caching with exponential backoff (including per-remote-server failures), suspension while offline; observable state publishes only on change.
- **critical, architectural: PERF-01 Whole-state snapshot persistence freezes the UI and spikes memory (stop-the-world saves).** Each sync batch is persisted in one SQLite transaction sized to the batch, on the store actor, never the main actor; no code path serialises or loads O(account) data; raw event JSON stored as received.
- **major, architectural: PERF-06 Per-event UI fan-out and O(N) re-sorts instead of coalesced diffs.** Store emits per-batch change sets; presentation coalesces per frame into minimal stable-identity diffs; one sync batch yields at most one UI transaction per visible list; room order maintained incrementally and applied atomically after catch-up.
- **major, architectural: PERF-13 Performance regressions shipped because nothing measured user-visible latency.** Budgets for cold launch, room open, keystroke-to-glyph, send-to-echo, sync batch processing and idle CPU, measured with OSSignposter at user-visible points and enforced by a seeded benchmark harness that fails the build.
- **major, architectural: PERF-05 Idle CPU and battery burnt by invisible or decorative animation and timers.** With the window occluded, minimised or idle, no animation or display link runs and no timer fires more often than the sync long-poll; animations only for visible layers, honouring Reduce Motion; no private API; idle CPU < 0.5% measured in CI.
- **major, architectural: PERF-08 Hidden-event floods and huge histories make rooms unopenable or un-scrollable.** Back-pagination targets visible items with adaptive page size and a lazy-loading filter excluding undisplayed types; runs of hidden events collapse into single model nodes; open time and memory independent of history; requests per scroll gesture capped with a visible loading state.
- **major, architectural: PERF-12 Slow servers and slow federation surfaced as frozen or failed UI.** Long operations are background jobs with progress, cancellation and inactivity timeouts that outlive their views; UI never blocks on requests; cheapest endpoints used for first paint.
- **major, local: PERF-10 Platform calls that block the main thread (notifications, store open, synchronous waits).** Main actor never performs file, database, network, keychain or UserNotifications calls synchronously; bounded queues never block a main-actor producer; a hang detector in tests reports stalls > 100 ms.
- **major, architectural: PERF-04 Crypto, store reads and O(N) autocomplete on the keystroke path.** The composer input path performs no store access, crypto, network or work proportional to room size; autocomplete runs on precomputed indexes off-main, cancelled per keystroke, capped; key pre-sharing is a debounced 'started composing' signal at low priority.
- **major, architectural: PERF-14 Room switching and opening a timeline are slow and get slower.** Selection acknowledged in the same frame; timeline shows the cached window from the DB within a fixed budget independent of history; small bounded LRU of warm timelines; scroll restored from stored anchors, not layout reads.
- **major, architectural: PERF-15 Ephemeral data (presence, receipts, typing) processed like timeline data; presence feedback loops.** Presence, typing and receipts merged into latest-value maps published at most once per frame (presence once per second), never re-laying out message rows; one stable presence per account from the owning process; /sync enforces a minimum interval and backoff on immediate empty responses.
- **major, architectural: PERF-07 N+1 store queries, per-item boundary crossings and missing indexes.** List-producing store APIs return a page in one query and one actor hop; disambiguation precomputed incrementally; renders never await per row; every runtime SQL statement has a plan without full scans of large tables.
- **major, local: PERF-11 Logging and diagnostics that slow the app or fill the disk.** Per-event code logs only at debug with lazy interpolation; info+ volume per sync batch bounded; interpolated values length-capped; retry loops log transitions not attempts; signposts mark user-visible intervals.
- **major, architectural: PERF-09 Head-of-line blocking in crypto: sends in small rooms wait behind big rooms.** Crypto work scheduled per room with priorities (send > key share for pending send > speculative > backup); one room never blocks another; Olm setup and OTK claims batched; send latency depends on devices without sessions, not total devices.

### memory-and-resource-usage

[failure-modes/memory-and-resource-usage.md](failure-modes/memory-and-resource-usage.md)

- **critical, architectural: MEM-01 Resident memory proportional to the whole account (rooms, members, receipts, events).** The database is the model; memory holds only the working set with byte-capped LRUs; RSS independent of rooms, members and receipts; sync responses applied room by room.
- **critical, architectural: MEM-02 Timeline and media work proportional to loaded history, not to what is visible (voice messages, images).** Bounded materialised timeline window with eviction to DB; media decoded only for visible rows at display size through a shared fixed-concurrency pipeline; waveforms from event metadata, never whole-file decode per tile.
- **critical, architectural: MEM-08 Disk-full and quota exhaustion treated as fatal, silent or destructive.** All writes transactional; SQLITE_FULL/IOERR abort without deleting existing state; sync pauses with a visible disk-full state and resumes; secrets never deleted on write failure; tokens rotated only after durable storage.
- **critical, architectural: MEM-04 Notification process leaks per event until killed, silently dropping notifications.** Fabric's agent RSS is flat over processed events and below a fixed budget; per-batch autorelease pools; cross-process lock and write transactions held only for bounded intervals.
- **major, architectural: MEM-03 Resource lifecycles without owners: listeners, handles, tasks and retain cycles leak over uptime.** Every subscription and task has exactly one owner whose deinit cancels it (structured concurrency, no unowned detached tasks); views observe weakly; logout cancels the session task tree and closes DB handles.
- **major, architectural: MEM-05 Large files and bulk operations buffered whole in memory (upload, download, export, encryption).** Attachments stream from file through AES-CTR and SHA-256 in fixed chunks to an upload task, and download to file with incremental decrypt and hash check; memory O(chunk); exports write incrementally.
- **major, architectural: MEM-06 Disk usage grows without bounds or eviction (caches, databases, WAL, logs).** Persistent state separated from caches; every cache has a byte budget and LRU eviction; WAL journal_size_limit with periodic truncating checkpoints; media as files indexed by the DB; storage use and clear-cache visible; logs only via unified logging.
- **major, architectural: MEM-10 Crypto bulk operations load every session at once (backup restore, export, reset, counts).** Every crypto-store operation over sessions is paginated or streamed with bounded memory; counts maintained incrementally; backup upload/restore/import/export are resumable background jobs below sends in priority.
- **major, architectural: MEM-07 Unbounded catch-up after sleep or downtime spikes memory and wedges the app.** Catch-up consumed in bounded batches each committed atomically with its token; to-device marked processed in the same transaction as effects; cancellation loses at most one batch; peak memory independent of downtime.
- **major, local: MEM-11 Native and decoded caches without byte accounting (image caches, storage engine caches, mmaps).** Decoded image caches costed by bytes with a global cap and purged on memory pressure; SQLite cache_size and mmap_size set explicitly, small for the agent; no full-resolution decodes for timeline display.
- **minor, local: MEM-09 Diagnostics and rare paths with unbounded allocations (logs, rageshakes, previews).** Log export streams OSLogStore entries to file; interpolated values capped; templating never re-scans substituted user content.

### startup-and-initial-sync

[failure-modes/startup-and-initial-sync.md](failure-modes/startup-and-initial-sync.md)

- **critical, architectural: STARTUP-04 Startup hangs forever with no progress, error or escape.** Startup is an explicit state machine with per-state timeout, progress and actionable error; no dependency on servers other than the account's homeserver; locks use liveness and monotonic leases (future leases expired); store open failure is an error, never a silent memory fallback.
- **critical, architectural: STARTUP-01 Initial sync as one huge, non-resumable response with total-duration timeouts.** Initial sync incremental and resumable (MSC4186 windows or filtered /v3/sync with lazy members), each batch committed with its position; inactivity-based timeouts; kill at any point resumes without redoing or exposing half-applied rooms.
- **critical, architectural: STARTUP-02 Cold launch does O(account) work before the first useful frame.** First frame from one indexed query of precomputed room summary rows, no network, no decryption, no per-room model construction; launch-to-interactive budget in CI.
- **critical, architectural: STARTUP-08 Long, blocking, non-resumable migrations at launch.** Small transactional versioned schema steps tested from every released schema; long data transforms run after first frame in resumable chunks with progress while the app stays usable; interruption resumes, never destructively restarts.
- **major, architectural: STARTUP-10 Launching offline or with the homeserver down: empty UI and wrong state derived for the session.** Launch never waits for network; cached room list, timelines, media and search work offline; server-derived state is tri-state (known, unknown, stale) and failures yield unknown-retry; online only after a successful response; offline logout supported.
- **major, architectural: STARTUP-09 Lazy-loading optimisations create 'missing' data mistaken for 'absent'.** Lazily loaded collections typed as partial vs complete; naming, DM detection, own membership and encryption recipients declare whether completeness is required and fetch it; own membership never inferred from absence.
- **major, architectural: STARTUP-07 New-device login: history decryption and key backup restore block or degrade the app.** After login, keys fetched from backup on demand for visible and notify-worthy events first, the rest in background with progress; UI interactive throughout; verification and recovery prompts never blocked.
- **major, architectural: STARTUP-06 Stale or empty data presented as current after launch or foreground.** Every list and timeline view model carries a freshness state (live, catching up, offline, never loaded) shown in the UI; timelines opened while catching up show a gap marker at the live edge; reorders after catch-up atomic.
- **major, architectural: STARTUP-03 Critical path contended by non-critical startup work.** Prioritised startup: cached UI, then room-list sync and its first response, then to-device/crypto, device queries, backup and preloading under coordinator budgets; capabilities and account data cached with validation.
- **major, architectural: STARTUP-05 Restarts and token issues trigger unexpected full initial syncs.** Sync position written in the same transaction as the batch; restart always resumes; full resync only on explicit server signal and reconciles without wiping; ignore/unignore refetches affected rooms only.

### rooms-membership-invites-spaces-dms

[failure-modes/rooms-membership-invites-spaces-dms.md](failure-modes/rooms-membership-invites-spaces-dms.md)

- **critical, architectural: Local room state diverges from server state (members, power levels, join rules) with no per-room resync.** Room state is a keyed map replaced only from server-declared snapshots (state_after, state block, GET /state). Timeline events never mutate it. Membership completeness is explicit and becomes partial on any limited sync. Encryption recipients are computed only from complete membership. Derived values are recomputed, never cached on members. Any room can be atomically re-fetched.
- **critical, architectural: Missing critical state makes the client send plaintext into an encrypted room.** Encryption state is a 3-valued enum and monotonic: once encrypted it is never cleared, stored apart from replaceable state. Sending plaintext requires NotEncrypted confirmed from a complete snapshot. Unknown blocks the send and fetches GET /rooms/{id}/state/m.room.encryption. DM creation always sets encryption in initial_state.
- **major, architectural: Space graph computed from partial or late state: missing rooms, hijacked top-level spaces, slow or expiring hierarchy, comparator panics.** The space graph is a derived index from persisted space state, with spec edge validation, cycle detection and a property-tested total order. Unjoined intermediates are resolved via cached /hierarchy. A change to the sync schema version forces re-fetch of new state types. Hierarchy pagination restarts on an unknown token.
- **major, architectural: Room upgrades and tombstones: duplicate rooms, lost settings, failed follow, loops, room-version semantics.** A RoomChain model with loop and merge detection that never fails sync. One list entry per chain. Per-room settings are migrated on joining the successor. The join uses via set to the tombstone sender's server. Unreads aggregate across the chain.
- **major, architectural: Join/leave/create return before the room exists locally; federated joins time out and are abandoned.** Membership changes are durable pending operations with local echo. They resolve on the sync-observed membership or a definitive error. A timeout or 5xx keeps the operation pending and retries. Alias joins resolve to a room ID and reuse existing records.
- **major, architectural: Power levels and authorization evaluated inconsistently on the client.** capabilities(user, room) is a pure function of room version, create event and power levels, computed from current state on demand. Edits patch the latest server state at submit time. Parsing follows room-version rules, and v12+ creators rank above any integer.
- **major, architectural: DM identity in whole-document m.direct account data: clobbered, wiped, mis-parsed.** Merge-type account data (m.direct, ignored users, power levels, space children) is written by one serial writer that fetches the latest server value immediately before PUT and patches minimally, aborting if the value is unknown. Parsing is per entry and lenient, and unknown entries round-trip.
- **major, architectural: Own membership inferred from sync sections and stripped stores: stuck/ghost invites, wrong room kind after leave and re-invite.** Own membership is an enum state machine driven only by our own m.room.member events and definitive HTTP outcomes. Stripped invite state is stored separately and deleted on transition. Local dismiss is always possible and persisted until a newer invite arrives. Rooms absent from a full sync are reconciled to left.
- **major, architectural: History around membership transitions: missing pre-invite history, pre-join UTDs as boundaries, rejoin gaps.** Invited to Joined discards cached timeline-start markers and starts a fresh chunk from prev_batch. Pagination stops only at m.room.create or an empty end. Pre-join UTDs render as 'history not shared', a distinct type.
- **major, local: Invites rendered or notified with blank or stale metadata; spam invites.** Invite is a separate type built from stripped state with non-empty fallbacks. Invites from ignored users or servers are dropped. Invite actions work offline as queued operations.
- **major, architectural: Starting a DM is a non-atomic multi-step flow: duplicates, lost drafts and first messages, inconsistent encryption.** One openDM(user) function: find an existing DM-flagged room where the user is the sole other member, else a single createRoom with is_direct, invite and an encryption initial_state. Drafts are keyed by target until the room exists. The first send waits for encryption state and the device list.
- **major, architectural: Bulk membership operations partially fail under rate limits, silently.** Bulk operations are persisted jobs with per-item status, executed through the global scheduler honouring 429 retry_after_ms, resumed after restart, with a final report. Destructive jobs exclude DMs by default.
- **major, architectural: Large-room membership is slow (N+1 store reads, per-member FFI, unvirtualized lists).** Member lists come from one SQL query returning value structs with disambiguation precomputed on write, rendered in a virtualized table. First screen of a 10k-member room in under 200 ms from local data.
- **major, architectural: Homeserver implementation variance (Synapse vs Conduit/tuwunel vs sliding-sync proxy) breaks membership assumptions.** Sync processing is correct for any spec-compliant server: lazy-loading may apply to incremental syncs, own member may be absent (fetch it), and leave echoes may never arrive.

### room-list-ordering-and-filtering

[failure-modes/room-list-ordering-and-filtering.md](failure-modes/room-list-ordering-and-filtering.md)

- **critical, architectural: List maintained by incremental event listeners misses triggers ('needs an extra message' to reorder or highlight).** Each room's persisted RoomSummary is updated in the same transaction as the sync, decrypt, redaction or receipt that changed its inputs. The list is a query over summaries with store-driven change notifications, independent of event types.
- **critical, architectural: One bad room or exception empties or freezes the whole list (or sync).** Per-room fault isolation: a summary failure yields a degraded row plus a fault log, never list or sync failure. All protocol enums have unknown(String) that round-trips.
- **major, architectural: 'Latest event' preview computed inconsistently: redacted, stale, missing local echo, outdated after restart.** One latestEvent(room) function recomputed in-transaction on insert, decrypt, edit or redact at or after the candidate, or on send-queue change. Explicit table-tested rules. Persisted in RoomSummary so startup needs no network.
- **major, architectural: Sort keys mixed from multiple sources and non-total comparators: wrong order, resurfacing rooms, panics.** One persisted monotonic activityKey per room (bump-event stream position; invite position for invites). Comparator orders by section, activityKey, roomId and is property-tested for strict weak ordering.
- **major, local: Room display name and avatar wrong (heroes, empty names, left members, aliases), stale until cache clear.** One spec-conformant displayName(room) (non-empty name, then canonical alias, then heroes excluding self, then 'Empty room (was X)'), recomputed on input change and used everywhere.
- **major, architectural: Room list performance: full recompute per sync, main-thread sorting, unbatched bursts, scroll jank.** Incremental O(k log n) maintenance off the main thread, at most one view publish per frame, virtualized NSTableView with precomputed row values. CI fails if a 500-room sync takes over 50 ms or any scroll frame exceeds 16 ms.
- **major, architectural: Filters, sections, tags and metaspaces disagree; aggregate badges don't match visible rows.** Filters are composable predicates over one summary store. A section badge is computed from exactly the rows shown by the same predicate. Tags apply via local echo.
- **major, architectural: Duplicated rows, holes and wrong-room taps from positional diffs and racing update sources.** The UI list is snapshots of room IDs produced by one serial actor. Diffs are by identity. Every snapshot has unique IDs (asserted). No positional patches cross threads or FFI.
- **major, architectural: Server-windowed (sliding sync) lists: incomplete, reload loops, missing rooms, required_state changes ignored.** Fabric maintains the complete room list and summaries locally regardless of protocol. Windowing is a priority hint only. A required-state schema bump triggers one full state refresh.
- **major, local: Interaction instability: list reorders under the pointer, selection waits for timeline load, search resets.** Selection is synchronous from cached timeline. Reorders are queued during hover or keyboard navigation and applied as animated moves. Search text is never reset by updates.
- **major, architectural: The list needs the network: empty or spinning offline, incomplete search without indication.** The full room set with summaries is persisted and rendered from disk with zero network I/O. List completeness state is explicit and shown. Expired positions trigger background catch-up without clearing the UI.
- **major, local: Room-level status (unsent or failed messages) not surfaced in the list.** RoomSummary carries sendQueueState. The list and a global indicator show failures regardless of the space filter.

### relations-edits-replies-reactions-threads

[failure-modes/relations-edits-replies-reactions-threads.md](failure-modes/relations-edits-replies-reactions-threads.md)

- **critical, architectural: Thread messages dropped, invisible or stale.** Thread = derived view of events with m.thread to root R in server order with gaps; existence independent of root load/decrypt/visibility (placeholder root); inserted by the per-room actor; bad events affect only their row.
- **critical, architectural: Redactions not propagated through derived views.** Redaction is one store transaction: strip per room version, invalidate relation rows and every derived value that read it (effective content, reply previews, summaries, notification content); security state stays monotonic; reply previews rendered from store at display time.
- **major, architectural: Events assigned to the wrong timeline (thread vs main).** Each stored event has threadRoot computed from its own m.thread or the target's threadRoot or server hint; unresolved resolved in the same transaction that inserts the target; views filter on it; outgoing thread replies always carry m.thread with fallback fields; notification actions carry the root.
- **major, architectural: Edits applied or not depending on load and arrival order.** Persistent relation index (target, type, relating event, sender, server order, validity) updated on every insert from any source regardless of target presence and on redaction; effective content is a function of original + valid replaces; bundled data inserted as ordinary rows.
- **major, local: Reply rendering depends on optional fields and fallbacks.** Replies rendered from m.in_reply_to event_id via store-backed loader with explicit placeholder/UTD/deleted states; received fallbacks stripped, never used as quote source; outgoing replies without fallbacks and working on UTD targets.
- **major, architectural: Encrypted relations and nested events not decrypted or mis-attributed.** Decoding assigns container room_id to every nested event; every encrypted event anywhere enters the same decrypt and retry-on-key index and writes back into the relation index.
- **major, architectural: Reactions double-counted, lost or resurrected.** Reaction rows (target, key, sender, eventID/txnID); counts = distinct senders per normalized key over non-redacted rows; echoes collapse by IDs; same rows feed thread and main views; store-side O(reactions) aggregation.
- **major, architectural: Local echo of relations: flip-flops, lost edits, invalid events.** Pending relations are provisional index rows keyed by transaction ID, ranked after confirmed ones; target echoes never discard them; relation echoes replace provisional rows in place; composer edit state independent of the item.
- **major, architectural: Server-side aggregation treated as authoritative when it is a hint.** Bundled data ingested as hints: relating events become index rows; bundled counts only for targets without local relations and marked approximate; local redaction wins over later snapshots unless the relating event returns at a newer position.
- **major, architectural: Request storms fetching related events.** One store-backed by-ID loader: SQLite first, coalesced concurrent requests, persisted results incl. negative with retry-after, concurrency limits; startup never awaits related-event fetches.
- **minor, local: Thread lists and thread timelines misordered.** Thread list ordered by latest thread activity in server order computed in store; thread timelines follow room order; /relations and /threads dir/order normalized per spec.
- **minor, local: Special aggregations (polls, beacons) implemented separately.** All aggregations are typed folds over relation-index rows with shared insert/redaction handling; fetched related events go to the index, never into timeline positions; unread rules classify relation types explicitly.

### media-attachments-thumbnails

[failure-modes/media-attachments-thumbnails.md](failure-modes/media-attachments-thumbnails.md)

- **critical, architectural: MEDIA-02 Uploads outside the durable send queue: lost, stuck, uncancellable, timed out by duration.** Media sends are persisted outbox entries with stages (prepare to temp file, upload with known length, progress, inactivity timeout and resumable retry, send event), cancellable at every stage, ordered with the room's queue, size-checked against m.upload.size; thumbnail failure never changes msgtype.
- **critical, architectural: MEDIA-04 Authenticated media migration broken by multiple URL-construction paths.** Exactly one component converts mxc to bytes or file URLs, choosing /_matrix/client/v1/media with the token when the server advertises v1.11+, following redirects, never embedding tokens in URLs given to other processes; no other code builds media URLs.
- **critical, architectural: MEDIA-01 Untrusted media metadata crashes clients or breaks layout.** Media content decodes into validated types (clamped positive integer dimensions, integer sizes or unknown); layout reserves clamped orientation-normalised space and reconciles with anchor preservation; Fabric's uploads write integer post-orientation dimensions.
- **critical, architectural: MEDIA-06 Media send path decides encryption separately, sending plaintext into encrypted rooms.** 'Room is encrypted' is monotonic room state; every send type goes through one function requiring an encryption decision from it; unknown state waits instead of defaulting to plaintext; only the lock holder encrypts.
- **major, architectural: MEDIA-07 Voice and audio decode per tile, wrong durations, playback and format gaps.** Duration and waveform from event metadata or a one-time capped streamed analysis; formats sniffed by content (ImageIO/AVFoundation) with mimetype as a hint; everything the OS decodes is displayed, else a Quick Look file row; downloads byte-exact.
- **major, local: MEDIA-08 URL previews leak URLs from encrypted rooms and slow the timeline.** Previews off in encrypted rooms unless opted in per room; fetches async, bounded, cached, cancelled offscreen, never blocking or reflowing the message; failure never affects message rendering.
- **major, architectural: MEDIA-03 Media fetches without a state machine: blank forever or retry storms, no cancel, misclassified errors.** One fetch state machine per media resource shared by all views: dedup, cancel when unwanted, exponential backoff with hourly budget, re-arm on path change and wake, inactivity timeouts, distinct error kinds.
- **major, local: MEDIA-05 Encrypted media costs: full downloads to show thumbnails, auto-downloading large files, poor client thumbnails.** Encrypted images display thumbnail_file (unencrypted ones the server's thumbnail), which always show; originals of either kind fetched on open or under one configurable size (5 MB by default, Never to 20 MB), never automatically above it; Fabric thumbnails via ImageIO at 2x display size, oriented, skipped if not smaller.
- **major, architectural: MEDIA-09 Media galleries and file lists incomplete or inconsistent with the timeline (especially E2EE).** Gallery is a query over the local decrypted event store extended through the room's gap machinery; redactions update gallery and evict cached media in the same transaction.
- **minor, local: MEDIA-11 Animated images autoplay against settings, animate constantly, or lose frames on send.** Animation decided after decoding (frames > 1) under one policy: autoplay on, Reduce Motion off, view visible, window key; paste and upload preserve original bytes for animated formats.
- **minor, local: MEDIA-12 Avatars wrong, stale or missing (fallback logic and cache invalidation).** Avatars derived by one function over complete-or-partial-marked state with the spec's DM fallback (never self); avatar thumbnails in the persistent offline cache; failures use the media retry policy.
- **minor, local: MEDIA-10 Local echo of sent media lost, then re-downloaded.** The prepared local file and thumbnail become the cache entries for the uploaded mxc URIs; local and remote echo share a transaction-id identity.

### search

[failure-modes/search.md](failure-modes/search.md)

- **critical, architectural: SEARCH-01 Separate, fragile local index for encrypted search (initialisation, keys, locks, corruption, crashes).** Full-text index is an FTS5 table in the same SQLite database as events, encrypted with the same key, updated in the same transaction; no separate passphrase or process; damage detected by integrity-check and rebuilt locally without network.
- **critical, architectural: SEARCH-02 Incomplete index coverage: crawler stalls, depends on backup keys, UI doesn't say.** Every stored event indexed when plaintext becomes available, including late keys via the session index; per-event failures recorded and skipped; per-room coverage tracked; resumable back-fill; results state coverage.
- **major, architectural: SEARCH-06 Room and people search coverage depends on server windows or the user directory.** Quick switcher and filter search a local index of all joined, invited and known rooms (names, aliases, topics, DM members) across spaces, offline at launch; people search merges local members with directory results; valid user ids always resolvable via profile lookup.
- **major, architectural: SEARCH-09 Jumping from a search result to its context is unreliable.** Opening a result opens an event-focused timeline from the local store around the event, back-filled into the same gap-aware chunks, anchored through image loads; navigation is a typed destination; search-only events reveal fillable gaps.
- **major, architectural: SEARCH-03 Query parsing and tokenisation: syntax injection, no partial words, no CJK, case and diacritics.** User text tokenised by Fabric and each token emitted as a quoted FTS5 string; no operators or column filters from input; trigram tokenizer (plus diacritic-folding word index) with case folding; prefix fallback for short queries.
- **major, local: SEARCH-07 Search and filtering performance (per-keystroke cost, indexing CPU).** Room filter queries < 1 frame for 5,000 rooms off-main; message search first page < 100 ms at 1M events; index maintenance incremental within sync transactions; FTS optimize only when idle.
- **major, architectural: SEARCH-04 Results inconsistent with edits, redactions, retention and the timeline.** Index stores each original event's current text (latest valid edit wins); redaction and retention purge delete index rows and cached media in the same transaction; results rendered by the normal row renderer; counts from the local set.
- **major, local: SEARCH-05 Search UI races: keystrokes dropped, dialogs closing, stale results, crashes before sync.** Native search fields never reset by results; queries carry sequence numbers and only current results apply; panels take first responder synchronously; cancel restores prior list and scroll; search works at any sync state.
- **major, architectural: SEARCH-08 Mixed local and server search semantics confuse and mislead.** One search model: local index first for all rooms, optionally extended by server /search for unencrypted unloaded history; merged, de-duplicated by event id, labelled by source; errors never contain URLs or tokens.
- **minor, local: SEARCH-10 Long-running searches without cancellation, progress or bounded error handling.** Each search is a cancellable task tied to its query; progress shown for server and back-fill; errors inline once per query, never looping modals, never containing URLs or tokens; pagination halts on error until retry.

### rendering-formatting-text-html-markdown-emoji

[failure-modes/rendering-formatting-text-html-markdown-emoji.md](failure-modes/rendering-formatting-text-html-markdown-emoji.md)

- **critical, architectural: RENDER-01 Poison events: one malformed or unusual event crashes the room or the app.** Decoding any event is total (typed view plus raw JSON, invalid fields become unknown); rendering per row cannot affect other rows or the process; invalid rows render an 'unsupported event' tile; text ranges by grapheme cluster on the same string instance; fuzzing in CI.
- **critical, architectural: RENDER-02 User content fed into template, regex or Markdown engines that re-scan it.** Localisation formatting single-pass positional (arguments never re-scanned); no backtracking regex on unbounded user text; composer never sends text shorter than what the user sees without preview and falls back to literal; replacements at word boundaries only.
- **major, architectural: RENDER-03 Markdown dialect and activation surprises; sender and receiver render differently.** Receivers never interpret body as Markdown (render sanitised formatted_body or plain body with linkification); composer is rich text with Markdown as visible input shortcuts; URLs, mxids and code opaque; body and formatted_body generated from one model; plain messages carry no formatted_body.
- **major, architectural: RENDER-09 Bidirectional text: RTL marks leaking, mixed direction, layout collisions, invisible controls copied.** User-controlled strings in templates wrapped in FSI/PDI; per-paragraph natural direction; timestamp and receipt placement mirrors paragraph direction; copy returns the source text exactly.
- **major, local: RENDER-07 HTML subset handling: sanitising, escaping, unsupported elements.** Spec-matching allowlist sanitiser (data-mx attributes, mxc-only images, tables, details, code with language); unknown elements degrade to text; normalised blocks; no linkification in code; entities decoded once; no external image fetches.
- **major, architectural: RENDER-10 Mentions and pills: raw mxids, wrong wire format, composer attachments crashing on macOS.** Composer pills are NSSecureCoding NSTextAttachment subclasses with plain-text fallback; outgoing mentions set m.mentions and matrix.to links; incoming pills resolve from the local member store without layout jumps.
- **major, local: RENDER-05 Reply fallbacks leaking into timeline, notifications, previews and edits.** Fabric never sends fallbacks; one pipeline step strips mx-reply and leading '> ' fallback (when in_reply_to present) before any surface sees the text.
- **major, architectural: RENDER-11 Sender identity display: impersonation, disambiguation, historical vs current profiles.** Sender names resolved from room state at the event, then current state, then mxid; disambiguation by confusable skeleton (NFKC, case fold, confusables, invisible and bidi controls stripped); names always plain text; mention detection via m.mentions or literal escaped word-boundary matching.
- **major, architectural: RENDER-04 Editing loses original formatting; historical edits rendered incrementally.** Edits load into the same rich-text model (own messages' model stored locally; others parsed losslessly for the subset); edits aggregated in the store and applied before first display.
- **major, architectural: RENDER-06 Divergent render paths for the same content across surfaces.** One parser yields a typed document tree (spec allowlist, entities decoded once); all surfaces consume projections (attributed string; plain text with resolved names for notifications, previews, accessibility, search; export serialiser).
- **minor, architectural: RENDER-08 Emoji and grapheme handling: fonts, sizes, ZWJ sequences, truncation.** System emoji font only; all user-visible string operations work on Character (grapheme clusters) and Unicode emoji properties; reaction keys compared exactly as sent.
- **minor, local: RENDER-12 Line breaks and paragraphs lost or added between composer, wire and display.** One newline semantics: composer newline is a hard break in body (newline) and formatted_body (br); blank line separates paragraphs; renderer maps br and blocks without adding or removing lines.

### desktop-native-integration-ui-ux

[failure-modes/desktop-native-integration-ui-ux.md](failure-modes/desktop-native-integration-ui-ux.md)

- **critical, architectural: DESKTOP-01 OS secret-store failures treated as 'no secret', destroying or orphaning the session.** Typed keychain results (found, notFound, locked or interaction-not-allowed, denied, unavailable); only notFound on a never-initialised store may create secrets; other failures leave data untouched and wait/retry; shared access group and stable signing identity for app and agent; logout deletes every Fabric item.
- **critical, architectural: DESKTOP-02 Single-instance and cross-process ownership locks that hang, race or corrupt.** Ownership is an OS advisory lock on a dedicated file plus a lease with pid, boot session id and monotonic deadline; staleness by liveness and monotonic time, future leases expired; taken per sync cycle outside the hot DB; only the owner performs Olm/Megolm writes.
- **critical, architectural: DESKTOP-12 Credentials and crypto state split by updates, reinstalls, data clearing or device transfer.** Credentials and Olm account are bound (store records device id and identity key; keychain item records store id); any missing side or mismatch means never reusing the device id: discard the orphan, log out server-side if possible, fresh login; keychain items non-synchronizable and ThisDeviceOnly.
- **major, local: DESKTOP-04 Keyboard shortcuts that depend on layout or override OS conventions.** All app shortcuts are NSMenuItem key equivalents (character-based, localised, discoverable); no custom keyDown interception of keys owned by menus or the text system; no reuse of reserved macOS combinations.
- **major, architectural: DESKTOP-05 Focus management: composer loses focus and keystrokes land in the wrong field.** Explicit per-window focus owner state; transient UI restores the previous owner; panels become first responder synchronously in the shortcut handler; keystrokes during transitions delivered in order to the intended field; type-to-focus forwards the first character.
- **major, architectural: DESKTOP-09 Background presence: tray, dock, login items and updater fail silently.** Agent SMAppService status read at every launch and on change; requiresApproval, notRegistered and notFound surfaced with a fix path and a notifications-at-risk indicator; agent launch needs no UI, keychain prompt or network; dock badge from the same counts as notifications, distinguishing highlights.
- **major, local: DESKTOP-07 Copy, paste and drag-and-drop correctness and limits.** Paste reads the richest supported type with line breaks preserved and size thresholds (large text offered as a file); paste and drop idempotent per change count; copy writes plain plus rich representations of actual content (full-resolution images via the media client); drag-out uses file promises.
- **major, architectural: DESKTOP-03 Sleep, wake and network changes: slow recovery, stale connections, notification floods.** On didWake or NWPathMonitor change, cancel and restart the long poll with a fresh connection, reset backoff, re-arm media; monotonic timers; catch-up notifications coalesced per room with at most one sound.
- **major, local: DESKTOP-10 External links, deep links and notification activation broken.** matrix: URIs and matrix.to links parsed into typed destinations handled in-process; notification activation carries a typed destination and works whether or not the app was running; unknown links via NSWorkspace with surfaced errors; OAuth via ASWebAuthenticationSession.
- **major, local: DESKTOP-11 Runtime and platform dependency failures (private API, OS version support).** No private API, swizzling or undocumented defaults; minimum macOS declared in bundle and package; newer APIs gated with compiler-checked availability.
- **major, architectural: DESKTOP-06 Custom editor models break native text input (spell check, autocorrect, replacements, dictation).** NSTextView's NSTextStorage is the single source of truth; Fabric observes changes and derives content at send; no storage rewrites on key events beyond shouldChangeText-aware edits preserving marked text; all OS text services enabled.
- **minor, local: DESKTOP-08 Window, layout and appearance state not following the system.** Frame autosave for windows and splits; dynamic NSColors resolved against effective appearance; first window created with correct appearance and background; AppKit popover positioning; font preferences independent of appearance.

### accessibility-i18n-input

[failure-modes/accessibility-i18n-input.md](failure-modes/accessibility-i18n-input.md)

- **critical, architectural: I18N-02 Custom-rendered timeline and controls invisible or noisy to screen readers.** Every timeline row exposes an accessibility element (role, label with sender, plain body and time) with custom actions (reply, react, edit, thread, copy, view source); receipts summarised or hidden; new messages announced once and rate-limited; every control labelled, enforced by an AX-tree test.
- **critical, architectural: I18N-01 IME composition broken by composer logic (CJK, Hangul, pinyin, dead keys, accent picker).** While hasMarkedText is true, Return commits per the input method and never sends, and no Fabric logic modifies text storage; composer reactions run after commit synchronously with input events; dead keys and accent picker pass through NSTextInputClient untouched.
- **critical, architectural: I18N-04 Localised strings that crash or break features, including notifications.** Every localised format string tested against the base for placeholder count, positions and types; formatting never throws (fault log plus base string); notification title/body have a non-localised fallback so localisation can never suppress a notification; user content only as arguments.
- **critical, architectural: I18N-09 Locale-sensitive string operations applied to protocol data (Turkish I).** Protocol identifiers are typed and compared byte-exactly; required case-insensitivity uses explicit ASCII folding; localized case mapping, Locale.current formatting and NumberFormatter never touch wire data; numbers in URLs and JSON use the POSIX locale.
- **major, architectural: I18N-05 Translations loaded at runtime fail, showing raw keys or 'Missing translation'.** Localised resources compiled into app and agent bundles and loaded synchronously by the system with preferred-languages then base fallback; unknown locales never block launch; any in-app override sets AppleLanguages for both processes.
- **major, local: I18N-03 Keyboard navigation traps and regressions.** Every pane reachable via the AppKit key-view loop and menu shortcuts; lists support arrows and type-select; autocomplete takes arrows and Return/Tab without permanently stealing focus; Escape restores the previous owner.
- **major, local: I18N-08 Visual accessibility: contrast, colour-only cues, text size, motion.** Text colours meet WCAG AA in light, dark and Increase Contrast, checked by test; links marked without colour; Reduce Motion, Reduce Transparency and Increase Contrast honoured; layouts scroll rather than clip at large text sizes.
- **minor, local: I18N-07 Locale-unaware dates, times and time zones.** All displayed dates via Date.FormatStyle with autoupdating locale, time zone, calendar and hour cycle; refresh on NSSystemTimeZoneDidChange, NSCurrentLocaleDidChange and day rollover; timestamps stored as UTC.
- **minor, local: I18N-10 Font coverage and text expansion break layouts and legibility.** System fonts with platform cascade lists; no bundled font required to render text; intrinsic-size layouts with wrapping; pseudo-localisation in UI tests.
- **minor, local: I18N-06 Composer transformations corrupt what the user typed.** Transformations deterministic, word-boundary anchored, visible before send, undoable in one step, disabled during composition.

### voip-calls

[failure-modes/voip-calls.md](failure-modes/voip-calls.md)

- **critical, architectural: Incoming call ring missed or late.** Call-starting events processed first in each batch with full context; undecryptable ones retried until lifetime and in DMs ring as 'Incoming call from sender' anyway; failures elsewhere never delay the ring; ring lasts the declared lifetime
- **major, architectural: Media capture lifecycle and permissions (TCC, no camera, device changes, camera left on, consent).** Capture devices owned by exactly one session and released on every transition to ended; request camera/mic/screen authorisation before capture with specific error mapping; answering never requires camera (audio-only, video recvonly); voice never enables camera; fallback to system default and follow default changes unless pinned
- **major, architectural: Call lifetime tied to UI components; duplicate sessions; wedged state machines.** Sessions in a registry outside UI, at most one per (room, device); explicit state machines where every state reaches ended; ended releases capture, power assertions, network and cancels delayed leaves; views observe only
- **major, architectural: MatrixRTC membership liveness, delayed events and media key distribution.** Membership liveness from delayed-event heartbeats with server-relative time; one delayed leave per session cancelled on end; rate-limited refreshes back off without leaving; media keys sent only by crypto owner, re-sent on participant/device change, failures retried and surfaced
- **major, architectural: Ringing does not stop when answered elsewhere, declined or cancelled.** Ring has a hard local deadline = remaining lifetime; stops on own-device answer/select_answer/reject, caller hangup/cancel, RTC decline or own membership elsewhere; sync keeps long-polling while ringing; one missed-call notification replaces it unless answered elsewhere
- **major, local: TURN/ICE configuration, credential expiry and misleading errors.** TURN credentials cached with ttl in seconds, refreshed before half TTL and at call start; each URI validated separately, invalid dropped with warning and call proceeds; peer connection errors reported as network/TURN, never microphone
- **major, architectural: Ghost rings for calls that already ended.** Ring decided after applying the whole batch and decrypting; only if no answer/reject/select_answer/hangup from any party or own device and inside lifetime measured in server time (missing age never zero); paginated/context/search events never ring
- **major, architectural: Incoming call alert lives in a UI widget instead of a system alert from the sync owner.** Alert produced by the call state machine in the sync owner (agent or app) as a system notification with Answer/Decline actions; Decline sends m.call.reject or RTC decline without UI; no dependency on any window
- **major, architectural: Glare and multi-device answer races.** Coexisting incoming/outgoing invites for a room resolved deterministically by the spec glare rule converging on one call with two-way media; busy users reply busy or call-waiting, never silent drop
- **minor, local: Signalling interop: versions, event type variants, call push rules.** Send spec-conformant events; accept string/number version, v0 without party_id, stable and unstable notify/RTC types; call-starting events go through call push rules and V1 decision, never an unknown-type drop
- **minor, local: Calls keep the machine awake or the sync loop hot.** IOPMAssertion held only while a session is in active media state and released on ended; sync always long-polls regardless of call state

## Methodology

1. `harvest.py` fetched every issue and PR (metadata plus the first 4,000 characters of the body) from the 21 repositories through the GitHub REST API, following cursors back to the first item: 145,253 items.
2. `prepare.py` dropped feature requests and tasks (by label), bot, release, dependency and translation items, and kept PRs only when they look like fixes: 76,410 items.
3. `digest.py` matched the corpus against regex sets for 26 failure domains and wrote per-domain digests (counts per repo and per year, top 150 items by signal) plus a per-repo high-signal list (every S-Critical, S-Major plus O-Frequent, X-Regression, Z-Chronic and Z-UISI item, and the top 60 by reactions and comments).
4. Five research agents, each owning a group of domains, read the digests, ran their own searches across all repositories and years, walked each domain year by year so older and quieter failures were included, read bodies locally, traced issues to their fix PRs, and read discussions on GitHub for the most important items. They wrote one report per domain and returned structured results.
5. This file was assembled from those results: the root-cause laws are a synthesis across all five groups, and the tables are generated from the structured results.

Limits: synapse issues were transferred to element-hq in December 2023 (sydent and sygnal in 2025), so their dates are transfer dates. Bodies were truncated to 4,000 characters; discussions were read on GitHub only for the most important items. Severity and frequency ratings are the researchers' judgement backed by the cited evidence and match counts.
