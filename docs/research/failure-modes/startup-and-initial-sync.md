# Failure modes: startup and initial sync

Scope: cold launch to usable UI, login to first usable room list, initial
sync (and its resumption), catch-up after downtime, restarts that wrongly
trigger full resyncs, startup hangs and spinners, migrations run at launch,
and the "stale data presented as current" problem right after launch.

## Overview

The digest matched 469 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 120 | matrix-js-sdk | 21 |
| element-android | 68 | matrix-ios-sdk | 20 |
| element-ios | 46 | riot-android | 19 |
| element-x-ios | 33 | hydrogen-web | 18 |
| matrix-rust-sdk | 29 | sliding-sync | 13 |
| element-x-android | 25 | element-desktop | 7 |
| matrix-react-sdk | 22 | element-meta 4, element-call 2, MAS 1 | |
| synapse | 21 | | |

By year: 2015=8, 2016=19, 2017=32, 2018=32, 2019=28, 2020=54, 2021=59,
2022=62, 2023=74, 2024=46, 2025=27, 2026=28.

How it evolved:

- 2015-2018: initial /sync returned the whole account in one response.
  Clients timed it out mid-download (element-web#2737), showed raw 504s
  (element-ios#734), persisted partial state when killed during loading
  (riot-android#1292), and took 20+ s of 100% CPU to process it
  (element-web#212). Cold launches got slower with each feature (encryption
  made riot-android launch "take a few seconds" instead of WhatsApp-instant,
  riot-android#753; "Riot startup is terribly slow", #2709).
- 2018-2022: lazy-loading members cut initial sync size but introduced
  missing-state bugs (element-web#7303, #17808, #22565). Desktop users hit
  "stuck on spinner" at login and on autostart (element-web#16503, #18625),
  unexpected full initial syncs (element-ios#5873, element-android#2841), and
  E2EE work during initial sync (element-ios#4307, #6240).
- 2023-2026: Element X bet on sliding sync to "launch and sync instantly"
  (~100 ms at FOSDEM 2023). It regressed to ~4 s within months
  (element-x-ios#1509) and was still ~5 s in 2025 (element-x-ios#4102), with
  causes that are startup-scheduling mistakes, not protocol limits: parallel
  non-critical requests (10 MB of /keys/query), to-device blocking the first
  response (element-x-ios#681), re-downloading account data, and not
  persisting the sync position (matrix-rust-sdk#3936). Element Web's Rust
  crypto migration added "Hang tight" screens that never finished
  (element-desktop#1849, #2242).

The persistent lesson: startup is a scheduling problem. Every regression
came from putting work of unbounded size, or work that is not needed for the
first frame, on the critical path, and from treating startup as a linear
script rather than a state machine with timeouts, progress and recovery.

---

## STARTUP-01. Initial sync as one huge, non-resumable response with total-duration timeouts

- **Severity / frequency:** critical, chronic (2016-2023). **ARCHITECTURAL.**
- **Symptom:** initial sync never completes on slow links ("took 10 mins on
  3G because the SDK kept knifing the request mid-download"); "Importing
  account" stuck forever; 504 errors shown to users; a client killed during
  loading restarts with no rooms or with partial room state persisted as if
  complete; servers OOM generating the response.
- **Root causes:** a single response containing the whole account;
  client-side timeouts measured on total request duration, not inactivity;
  progress not persisted, so any failure restarts from zero; partial results
  written without marking them partial (element-web#16749); one response
  whose size and generation time grow with account size (sliding-sync#16:
  36 s; sliding-sync#258: 7.5 GB on the synchrotron).
- **Triggers:** large accounts, mobile or censored networks, app killed or
  backgrounded during login, servers that take minutes to build the
  response.
- **Affected:** Riot Web 2016, Element iOS 2016, hydrogen 2020-2021,
  Element Android 2020-2022, Element Desktop 2018, sliding sync proxy 2022-2023.
- **Fix history and recurrence:** retry instead of timeout (element-ios#734),
  handle connection errors during initial sync (hydrogen-web#264), sliding
  sync for paginated initial sync. Each client rediscovered the timeout and
  partial-state problems independently.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/2737 (initial sync knifed mid-download on slow bandwidth)
  - https://github.com/element-hq/element-ios/issues/734 (slow initial sync times out with 504)
  - https://github.com/element-hq/hydrogen-web/issues/23 (initial syncs longer than 30 s must work)
  - https://github.com/element-hq/hydrogen-web/issues/264 (connection error during initial sync)
  - https://github.com/element-hq/element-android/issues/983 (stuck on "Importing account")
  - https://github.com/element-hq/element-android/issues/7516 (initial sync never completes with a server version)
  - https://github.com/element-hq/element-web/issues/7131 (desktop won't finish initial sync)
  - https://github.com/element-hq/element-web/issues/6292 (initial sync never completes for one account)
  - https://github.com/element-hq/element-web/issues/16749 (bad initial sync persists partial room state)
  - https://github.com/element-hq/riot-android/issues/1292 (killed during loading: no rooms afterwards)
  - https://github.com/matrix-org/sliding-sync/issues/16 (initial sync slow and big)
  - https://github.com/matrix-org/sliding-sync/issues/258 (initial sync uses 7.5 GB on the server)
- **Why architectural:** resumability needs the sync engine to persist
  progress atomically per batch and the store to distinguish "complete room"
  from "partially known room"; neither can be added late without changing
  the data model.
- **Fabric invariant:** initial sync is incremental and resumable: sliding
  sync (MSC4186) with windowed room lists, or /v3/sync with a filter that
  lazy-loads members and limits timelines, applied in batches; each batch is
  committed with its position; network timeouts are inactivity-based; a kill
  at any point resumes without redoing committed work or exposing
  half-applied rooms as complete.
- **Regression test:** seed a 2,000-room account. Fault-inject `kill -9` of
  Fabric at 20 random points during initial sync; after each restart assert
  (a) the next request resumes from the stored position, (b) no room is shown
  with incomplete required state, (c) the final store equals a reference
  sync. Throttle the proxy to 20 KB/s: initial sync completes (no request
  cancelled while bytes flow).

## STARTUP-02. Cold launch does O(account) work before the first useful frame

- **Severity / frequency:** critical, chronic (2015-2026). **ARCHITECTURAL.**
- **Symptom:** "Initial load takes >20 s of 100% CPU" (2015); launch slowed
  after encryption landed (2016); Element R took 60+ s to clear the spinner;
  Element Web reprocessed its saved sync for 30-35 s; Element X launch
  regressed from 200 ms to 4-5 s; Element X Android takes 3 s where Signal
  takes under 1 s.
- **Root causes:** replaying the entire persisted state (PERF-01) and
  rebuilding in-memory models for every room before showing anything;
  decrypting room previews eagerly (element-ios#6240); preloading
  low-priority room lists (element-web#5935); room list filtering set up on a
  cold cache (matrix-rust-sdk#2427); room info computation that could make
  network calls (matrix-rust-sdk#2421); per-room processing done serially
  (matrix-js-sdk#5095).
- **Affected:** every client generation.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/212 (2015: initial load >20 s of 100% CPU)
  - https://github.com/element-hq/riot-android/issues/753 (2016: launch slowed after encryption)
  - https://github.com/element-hq/riot-android/issues/2709 (2018: startup terribly slow)
  - https://github.com/element-hq/element-web/issues/5935 (preloading low-priority list makes startup slow)
  - https://github.com/element-hq/element-web/issues/26352 (Element R: over 60 s to load)
  - https://github.com/matrix-org/matrix-js-sdk/pull/5095 (30-35 s processing saved sync at startup)
  - https://github.com/element-hq/element-x-ios/issues/1509 (launch 200 ms to 4 s)
  - https://github.com/element-hq/element-x-ios/issues/4102 (launch ~20x slower than it should be)
  - https://github.com/element-hq/element-x-android/issues/6501 (3 s startup vs <1 s for Signal)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2427 (fuzzy search regressed startup)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/2421 (remove is_encrypted from RoomInfo: network calls)
  - https://github.com/element-hq/element-ios/issues/6240 (thousands of decryptions to build previews)
- **Fabric invariant:** the first frame (window plus cached room list) is
  produced from one indexed query of the visible rooms' summary rows
  (precomputed name, avatar, preview text, counts) with no network, no
  decryption and no per-room model construction; everything else is
  deferred. Launch-to-interactive has a CI budget (e.g. 300 ms warm, 600 ms
  cold, 2,000 rooms).
- **Regression test:** seed the store with 2,000 rooms (100k events);
  measure `OSSignposter` interval from process start to first room-list
  paint with the network blocked at the proxy; fail over budget. Assert zero
  decrypt calls and zero HTTP requests before first paint.

## STARTUP-03. Critical path contended by non-critical startup work

- **Severity / frequency:** major, recurrent (2017-2025). **ARCHITECTURAL**
  (startup scheduler).
- **Symptom:** the sync spinner stays for seconds every launch; the first
  room-list response arrives slowly because 10+ parallel /keys/query
  requests (10 MB) and an encryption sync loop run at the same time; the
  first sync waits on /keys/query (15 s on Dendrite); hundreds of /event
  requests block startup; account data (264 KB) and the 4S default key (four
  times) are refetched each launch; overnight to-device backlogs delay the
  first response.
- **Root causes:** everything started at once with no priorities; device
  list catch-up on startup scanning all changes since a stale token
  (element-web#3127, 2017); to-device delivery forced into the same response
  as room data (element-x-ios#681); failures not cached so keys are
  re-queried every launch (element-x-ios#4102); `/versions` fetched before
  anything else (matrix-rust-sdk#2372).
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/4102 (parallel keys/query and loops slow the critical room-list request)
  - https://github.com/element-hq/element-x-ios/issues/681 (don't block initial sync on to-device messages)
  - https://github.com/element-hq/element-x-ios/issues/2062 (sync times regressed after backup added)
  - https://github.com/element-hq/element-ios/issues/7467 (first sync hangs on /keys/query)
  - https://github.com/element-hq/element-web/issues/3127 (2017: complex/slow device-change query on startup)
  - https://github.com/element-hq/element-web/issues/30348 (hundreds of /event requests block startup)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2372 (cache server versions to improve launch)
  - https://github.com/element-hq/element-web/issues/33449 (console logging makes startup take over a minute)
- **Fabric invariant:** startup tasks have priorities: (1) show cached UI,
  (2) resume the room-list sync and apply its first response, (3) to-device
  and crypto catch-up, (4) device-list queries, backup, preloading. Lower
  priorities start only after (2) and run under the request coordinator's
  budget (PERF-03). Capabilities, versions and account data are cached with
  validation, not refetched before first sync.
- **Regression test:** proxy delays /keys/query, /account_data and
  to-device delivery by 10 s each: the room list updates from the first sync
  response before any of them complete; proxy logs show the room-list sync
  request is the first request after launch.

## STARTUP-04. Startup hangs forever with no progress, error or escape

- **Severity / frequency:** critical, chronic (2016-2026). **ARCHITECTURAL**
  (startup state machine).
- **Symptom:** infinite spinner on every launch until cache is cleared;
  stuck on spinner when started at login; "Setting up your account" for 4
  hours; app wedged because the default homeserver (matrix.org or element.io)
  is blocked even though the user's own server works; spinner forever after
  the clock was wound back following an unclean shutdown; first-sync errors
  (including MAU limits) swallowed; restarting during the spinner then
  reports "missing session data".
- **Root causes:** linear startup scripts with no per-step timeout or error
  surfacing (element-web#7148); dependencies on servers other than the
  user's homeserver (element-desktop#2755, element-web#28187,
  element-x-ios#3390); a cross-tab "session lock" whose staleness used wall
  clock timestamps, so a claim from the "future" blocked startup until the
  clock caught up (element-web#28168, fixed by #29558); persisted UI state
  (last room id) that crashed the restore path (element-web#5519); store
  initialisation errors that fell back silently to a memory store
  (element-web#33183).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/3971 (stuck in loading on every launch until cache cleared)
  - https://github.com/element-hq/element-web/issues/16503 (stuck on spinner when started at login)
  - https://github.com/element-hq/element-web/issues/18625 (restarting during the spinner causes session errors)
  - https://github.com/element-hq/element-x-ios/issues/2027 (stuck on "setting up account" with no feedback)
  - https://github.com/element-hq/element-x-android/issues/1384 (stuck at setup if sliding sync unreachable)
  - https://github.com/element-hq/element-desktop/issues/2755 (fails to start when element.io blocked, custom server)
  - https://github.com/element-hq/element-web/issues/28187 (stuck because default homeserver unavailable)
  - https://github.com/element-hq/element-x-ios/issues/3390 (hangs minutes when matrix.org blocked)
  - https://github.com/element-hq/element-web/issues/11655 (requests to matrix.org at launch while logged into another server; privacy)
  - https://github.com/element-hq/element-web/issues/28168 ("open in another window" spinner after clock wound back)
  - https://github.com/element-hq/element-web/pull/29558 (fix: treat future claims as now; shorter stale timeout)
  - https://github.com/element-hq/element-web/issues/7148 (errors on first sync swallowed, endless spinner)
  - https://github.com/element-hq/element-web/issues/5519 (persisted last room id makes reload hang)
  - https://github.com/element-hq/element-web/issues/33183 (falls back to in-memory store on startup)
  - https://github.com/element-hq/element-web/issues/30829 (stuck on spinner when already logged in)
- **Fabric invariant:** startup is an explicit state machine (open store →
  acquire or observe sync ownership → show cached UI → resume sync); every
  state has a timeout, an observable progress value and a user-visible error
  with retry; no state depends on any server other than the account's
  homeserver; locks use process liveness plus monotonic leases, and a lease
  timestamp in the future is treated as expired; a store that cannot be
  opened is an error, never a silent memory-only fallback; corrupt persisted
  UI preferences are discarded, not fatal.
- **Regression test:** fault-injection matrix, each must reach interactive
  UI or an actionable error within 5 s: DNS for matrix.org and element.io
  blackholed; account homeserver unreachable (cached UI shown, offline
  banner); stale lock file from a `kill -9`ed process with a lease
  timestamp one hour in the future (injected clock); corrupted "last room"
  preference; first /sync returns `M_RESOURCE_LIMIT_EXCEEDED`.

## STARTUP-05. Restarts and token issues trigger unexpected full initial syncs

- **Severity / frequency:** major, recurrent (2016-2025). **ARCHITECTURAL**
  (sync position persistence).
- **Symptom:** "lots of unexpected initial syncs", even while using the app;
  frequent "Importing account" twice a week; Element Desktop does a sync with
  no `since` after every restart; Element X re-ran initial sync after every
  restart until the position was persisted; ignoring a user forces an initial
  sync; login takes 30-40 s on accounts with expiring tokens; RiotX looped
  restarting its initial setup forever when migrating from Riot.
- **Root causes:** the sync token not persisted atomically with the data it
  covers, or persisted only periodically (PERF-01); sliding sync `pos` kept
  only in memory (matrix-rust-sdk#3936); features implemented as "throw
  everything away and resync" (matrix-rust-sdk#1703 for ignore/unignore);
  migration code that reset the store on each attempt (element-android#1699).
- **Evidence:**
  - https://github.com/element-hq/element-ios/issues/5873 (lots of unexpected initial syncs)
  - https://github.com/element-hq/element-android/issues/2841 (frequent unexpected initial syncs)
  - https://github.com/element-hq/element-web/issues/27969 (initial sync on every restart)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/3936 (persist sliding sync pos across restarts)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1703 (ignore/unignore followed by an initial sync)
  - https://github.com/element-hq/element-android/issues/1699 (infinite loop restarting initial setup)
  - https://github.com/element-hq/element-x-ios/issues/1554 (30-40 s logins with token expiry)
  - https://github.com/element-hq/element-web/issues/1306 (2016: failed catch-up sync leaves rooms stuck)
- **Fabric invariant:** the sync position is written in the same transaction
  as the batch it acknowledges; a restart always resumes from it; a full
  resync happens only on an explicit server signal (unknown/expired position)
  and reconciles into the existing store rather than wiping it; ignore and
  unignore are handled by targeted refetch of affected rooms.
- **Regression test:** restart Fabric 50 times at random moments during
  steady sync; the proxy asserts every /sync after the first carries
  `since` (or `pos`). Ignore then unignore a user: no request without
  position. Make tuwunel forget the position (sliding sync expiry): Fabric
  reconciles without deleting local timelines.

## STARTUP-06. Stale or empty data presented as current after launch or foreground

- **Severity / frequency:** major, recurrent (2018-2026). **ARCHITECTURAL**
  (freshness must be part of the view model).
- **Symptom:** opening from a notification shows a stale timeline with no
  spinner; in a busy room the view is stale for minutes and the user can
  send replies to stale context; E2E rooms appear blank after reload;
  messages only appear after the user sends one; the home screen is shown
  with no rooms before initial sync completes; room search returns partial
  results without saying so.
- **Root causes:** views render whatever is cached with no notion of how far
  behind it is; sync status is global or hidden; sliding sync room
  subscriptions racing with the timeline (element-x-ios#643); login flow
  showing the shell before the first sync (element-web#34872).
- **Evidence:**
  - https://github.com/element-hq/element-ios/issues/4471 (stale timeline after launching from push, no spinner)
  - https://github.com/element-hq/element-ios/issues/5127 (busy room stale for minutes, no warning)
  - https://github.com/element-hq/element-web/issues/7504 (E2E rooms stale or blank after reload for minutes)
  - https://github.com/element-hq/element-x-ios/issues/643 (messages didn't load until I sent one)
  - https://github.com/element-hq/element-web/issues/34872 (home screen shown before initial sync, no state)
  - https://github.com/element-hq/element-x-ios/issues/1203 (room list search should say results are incomplete)
  - https://github.com/element-hq/element-x-ios/issues/3009 (room list reorders in a spasm after launch)
- **Fabric invariant:** every room-list and timeline view model carries a
  freshness state (`live`, `catchingUp(since:)`, `offline`, `neverLoaded`);
  the UI shows it (subtle indicator while catching up, explicit banner when
  offline); a timeline opened while catching up shows a gap marker at the
  live edge until filled; room-list reorders after catch-up apply in one
  atomic update.
- **Regression test:** stop Fabric, have nio send 50 messages in a room,
  start Fabric with the proxy delaying /sync by 10 s, open that room from a
  simulated notification: the view shows a catching-up state and a gap at
  the end; after the delay the 50 messages appear in order, the indicator
  clears, and the room list reorders once.

## STARTUP-07. Login on a new device: history decryption and key backup restore block or degrade the app

- **Severity / frequency:** major, chronic (2020-2025). **ARCHITECTURAL**
  (overlaps PERF-02).
- **Symptom:** after logging in, recent history is UTD for ~10 minutes; key
  backup restore "takes forever (or fails entirely)"; the browser shows "page
  unresponsive" after login on a 300-room account; the UI freezes for 5
  minutes so the recovery passphrase cannot be entered.
- **Root causes:** backup restored all-or-nothing instead of incrementally
  by need; restore competing with to-device catch-up and key upload; UI
  thread doing decryption retries (PERF-02).
- **Evidence:**
  - https://github.com/element-hq/element-meta/issues/757 (users should read history rapidly on a new device; chronic)
  - https://github.com/element-hq/element-web/issues/19778 (loading megolm keys from backup incredibly slow)
  - https://github.com/element-hq/element-x-ios/issues/3045 (recent history doesn't decrypt on login for ~10 minutes)
  - https://github.com/element-hq/element-web/issues/23313 (locks up after login, browser unresponsive banner)
  - https://github.com/element-hq/element-web/issues/32131 (UI DoSed decrypting so the passphrase can't be entered)
- **Fabric invariant:** after a new login, keys are fetched from backup on
  demand for visible and notify-worthy events first (per-session backup
  lookups), then the rest in the background with progress; the UI stays
  interactive throughout and the verification or recovery prompt is never
  blocked by decryption work.
- **Regression test:** nio populates 200 encrypted rooms and uploads a key
  backup; Fabric logs in and enters the recovery key: the visible room's last
  20 messages decrypt within 2 s; keystroke latency stays under 50 ms while
  the full restore runs.

## STARTUP-08. Long, blocking, non-resumable migrations at launch

- **Severity / frequency:** critical when it happens, recurrent (2019-2025).
  **ARCHITECTURAL** (overlaps the storage domain).
- **Symptom:** "Hang tight. We are updating Element to make encryption
  faster" for hours, surviving restarts; migration of 80,000 sessions
  succeeds then the client goes idle and later cannot open its database;
  crash on launch with RealmMigrationNeededException after an update; crash
  in `setStore` at launch.
- **Root causes:** migrations run before the UI on the main path, with no
  progress persistence, no resumability and no recovery if interrupted;
  missing migration steps for schema changes (element-android#5243, fixed by
  bumping the version in #5245, still recurring for SDK users in #9040).
- **Evidence:**
  - https://github.com/element-hq/element-desktop/issues/1849 (stuck on "Hang tight" migration screen for hours)
  - https://github.com/element-hq/element-desktop/issues/2242 (stuck on update "Hang tight")
  - https://github.com/element-hq/element-web/issues/26948 (crypto v8 to v10 migration: stuck, then DB can't open)
  - https://github.com/element-hq/element-android/issues/5243 (crash on startup: RealmMigrationNeededException)
  - https://github.com/element-hq/element-android/pull/5245 (fix: increment schema version)
  - https://github.com/element-hq/element-android/issues/9040 (2025: RealmMigrationNeededException after SDK update)
  - https://github.com/element-hq/element-ios/issues/6187 (crash on startup in setStore)
- **Fabric invariant:** schema migrations are small, transactional,
  versioned steps tested from every released schema; any long data
  transformation runs in the background after the first frame, in resumable
  chunks with progress, and the app remains usable (degraded if needed) while
  it runs; an interrupted migration resumes, never restarts destructively.
- **Regression test:** keep fixture databases for every released schema;
  CI migrates each to head and verifies content. Run the largest data
  migration with `kill -9` at 10 random points; each restart resumes and the
  final result equals an uninterrupted run.

## STARTUP-09. Startup optimisations (lazy loading) that create "missing" data mistaken for "absent"

- **Severity / frequency:** major, recurrent (2018-2026). **ARCHITECTURAL**
  (data model must encode unknown).
- **Symptom:** after enabling lazy-loaded members, rooms show as "Empty
  room" or in the archive; sender names and avatars missing when scrolling
  back; read receipts blank; the client thinks the user left a room because
  its own member event was not in the initial sync (Conduit); E2EE messages
  sent before the full member list is known.
- **Root causes:** code assumed "not in my store" meant "does not exist"
  rather than "not loaded yet"; member lists loaded lazily but used as
  complete by encryption and naming logic; servers legitimately omit state
  under lazy loading (and sometimes wrongly, synapse#19455).
- **Evidence:**
  - https://github.com/matrix-org/matrix-js-sdk/pull/667 (2018: lazy-load room members)
  - https://github.com/element-hq/element-web/issues/7303 (state incomplete on joining a room with LL)
  - https://github.com/element-hq/riot-android/issues/2671 (rooms shown as "Empty room" with lazy loading)
  - https://github.com/element-hq/element-web/issues/17808 (sender profiles missing when scrolling back)
  - https://github.com/element-hq/element-web/issues/22565 (relies on own member event being in sync)
  - https://github.com/element-hq/element-android/issues/2518 (wait for all members before sending in E2E room)
  - https://github.com/element-hq/synapse/issues/19455 (sender member events missing from state_after)
- **Fabric invariant:** lazily loaded collections are typed as partial
  (`MemberList.partial(loaded:)` vs `.complete`); room naming, DM detection,
  membership of self and encryption recipient sets each declare whether they
  require completeness and fetch it if so; own membership is derived from the
  most reliable source available (state, invite/leave sections), never from
  the absence of an event.
- **Regression test:** with lazy-loading filters, nio fills a room with
  100 senders over 5,000 events; Fabric scrolls back: every sender shows a
  name (fetched on demand); sending an encrypted message encrypts to all 100
  members' devices (verified by nio peers decrypting).

## STARTUP-10. Launching offline or with the homeserver down: empty UI, wrong state derived for the whole session

- **Severity / frequency:** major, recurrent (2018-2025). **ARCHITECTURAL**
  (offline-first launch and capability state).
- **Symptom:** opening the app in airplane mode shows an empty, shimmering
  room list that "sits there trying to sync forever"; opening a room offline
  shows an undismissable error; the sliding-sync cold cache stopped being
  applied so offline launch shows nothing; restoring a session against an
  unreachable server shows an infinite spinner; with the homeserver down at
  launch the client decided key backup was disabled and nagged for the whole
  session, and showed spurious room-upgrade warnings because the capabilities
  request failed; the offline indicator clears when a sync starts rather than
  when one succeeds; no way to log out while the server is down; crash when
  starting without network.
- **Root causes:** first frame waits for the network; caches not read or
  not persisted (room list cache lost in Element X, element-x-ios#937);
  capability, backup and versions state derived from a failed request and
  cached as "false" for the session instead of "unknown, retry"; connectivity
  state tied to request start rather than success.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/937 (lost offline support; room list not cached)
  - https://github.com/element-hq/element-x-ios/issues/1257 (airplane mode: empty loading room list forever)
  - https://github.com/element-hq/element-x-ios/issues/1256 (offline: undismissable "Failed loading messages")
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1281 (sliding sync cold cache not applied; offline shows nothing)
  - https://github.com/element-hq/element-web/issues/7217 (server unreachable: infinite spinner restoring session)
  - https://github.com/element-hq/element-web/issues/10821 (HS offline at start: backup considered disabled all session)
  - https://github.com/element-hq/element-web/issues/20166 (server offline during load: spurious room upgrade warnings)
  - https://github.com/element-hq/element-x-android/issues/4286 (offline status cleared when sync starts, not succeeds)
  - https://github.com/element-hq/element-web/issues/6721 (no way to log out if homeserver is down)
  - https://github.com/element-hq/element-android/issues/1629 (crash when starting without network)
- **Fabric invariant:** launch never waits for the network: cached room
  list, timelines, media and search are fully usable offline; every piece of
  server-derived state (versions, capabilities, backup state, push rules) is
  tri-state (known value, unknown, stale) and a failed request yields
  "unknown, retry" rather than a cached negative; connectivity state is
  `online` only after a successful response; logout works offline (local
  wipe plus queued server logout).
- **Regression test:** with the proxy refusing all connections, launch
  Fabric on a seeded store: the room list, a room's cached timeline and local
  search work; no "backup disabled" or "room upgrade" prompts appear; restore
  the network: state refreshes within one sync without restarting.

---

## Cross-references

- Snapshot persistence and replay cost at startup: PERF-01.
- Decryption scheduling: PERF-02.
- Secret store and keychain failures at session restore: DESKTOP-01.
- Cross-process lock and clock handling: DESKTOP-02.
