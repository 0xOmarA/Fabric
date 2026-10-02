# Failure modes: performance, latency and CPU

Scope: UI hangs and jank, input latency, slow room switching, CPU and battery
burn (idle and active), request storms that cost CPU, and server slowness a
client must absorb without freezing. Memory growth, startup and search have
their own reports (memory-and-resource-usage.md, startup-and-initial-sync.md,
search.md); where a failure spans domains it is described once and
cross-referenced.

## Overview

The digest matched 3,642 complaint items across 20 repos.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1332 | element-call | 117 |
| element-android | 345 | matrix-js-sdk | 62 |
| element-ios | 264 | matrix-ios-sdk | 57 |
| synapse | 258 | element-meta | 46 |
| element-x-ios | 254 | element-desktop | 42 |
| matrix-rust-sdk | 229 | sliding-sync | 34 |
| matrix-react-sdk | 224 | hydrogen-web | 26 |
| element-x-android | 181 | matrix-authentication-service | 18 |
| riot-android | 135 | sygnal 9, sydent 7, vodozemac 2 | |

By year: 2015=33, 2016=174, 2017=211, 2018=227, 2019=269, 2020=368,
2021=371, 2022=456, 2023=535, 2024=343, 2025=369, 2026=286.

What dominates, and how it changed:

- 2015-2017 (Vector/Riot web, riot-android, early riot-ios): the client kept
  the whole account in memory and re-rendered on every event. Complaints were
  CPU spikes on presence and membership events (element-web#206, #3856), CSS
  spinners and typing animations eating a core (#329, #1315), "stop-the-world"
  IndexedDB saves (#3252, #3538), joining Matrix HQ freezing the browser for
  tens of seconds (#779, #1969), and battery drain from polling /sync
  (riot-android#616, #1715).
- 2018-2021: lazy-loading members (matrix-js-sdk#667) and the new room list
  (2020) fixed some O(account) costs but each brought regressions (#7163
  sorting members per member event, #14639 30 ms of layout per keypress). E2EE
  costs moved centre stage: decrypting every event at startup (#13266, 15
  minutes; element-ios#4307), encryption taking 60 s in big rooms (#15476),
  and GPU/CPU burn from blur and animation (#18730, #19013, #21793).
- 2022-2026: Element R and Element X moved crypto and sync into
  matrix-rust-sdk. The class of failure did not disappear; it moved. Request
  loops (/keys/query at 60 per second, element-web#27165, #27867), backup
  marking that decrypted every session (#26488), N+1 store queries over the
  FFI boundary (matrix-rust-sdk#1979, #2535), missing SQLite indexes
  (matrix-rust-sdk#5572, a query taking 14 minutes), local room-list sorting
  stutter (element-x-ios#3035) and launch time regressing from ~100 ms to ~5 s
  (element-x-ios#1509, #4102). The old web client still regresses too: the
  sync accumulator blocked the main thread for 2.5 s in 2025
  (matrix-js-sdk#4961), eight years after the first "stop-the-world" bug.

The single strongest signal is recurrence: the same failure appears in
riot-web in 2016, in Element Web in 2021 and in Element X in 2024-2025, with
different code each time. Every recurrence below is a design property
(unbounded work proportional to account size, work on the input or UI path,
uncoordinated requests), not a coding slip.

Failure modes are ordered by severity times frequency.

---

## PERF-01. Whole-state persistence snapshots freeze the UI and spike memory ("stop-the-world saves")

- **Severity / frequency:** critical, chronic (2017-2026). **ARCHITECTURAL.**
- **Symptom:** the UI locks for 200 ms to 7 s each time the client persists
  sync state; typing lags, frames drop; in long-running desktop sessions the
  renderer OOMs (white screen) during overlapping saves while the laptop
  sleeps; startup spends 30+ s re-processing a giant saved sync response.
- **Root cause:** matrix-js-sdk persists a single "sync accumulator" blob:
  the merged /sync response for the whole account (all rooms' state, timeline
  tails, receipts, account data), serialised and written to IndexedDB as one
  value every few minutes. Cost is O(account), not O(delta). Serialisation
  (`recursiveMapToObject`, `getJSON`) runs on the main thread; persists could
  overlap; the blob also never evicted members or receipts, so it grew without
  bound (see MEM-01). At startup the client deserialises and replays the
  whole blob before it is usable.
- **Triggers:** large accounts (hundreds of rooms, big rooms), long uptime,
  laptop sleep (browser timers fire every few minutes during dark wake so
  writes pile up), slow disks.
- **Affected:** Element Web/Desktop and every matrix-js-sdk consumer,
  2017-2026; analogous designs in matrix-ios-sdk (MXFileStore re-encoding
  every event with NSCoder, matrix-ios-sdk#315) and Element Android (Realm
  copies of whole objects, element-android#1025).
- **Fix history and recurrence:** Feb 2017 IndexedDB store introduced
  (matrix-js-sdk#363) and immediately caused 200-400 ms freezes on each event
  (element-web#3252); "fixed", recurred a month later as 3-7 s freezes
  (#3538); moved to a web worker (matrix-js-sdk#412). 2022: overlapping
  persists caused OOM during sleep (element-desktop#680), patched with an
  in-flight flag (matrix-js-sdk#2392, #2569). 2025: still blocks the main
  thread for 2.5 s (matrix-js-sdk#4961) and startup replay took 30-35 s until
  a `Promise.all` patch (matrix-js-sdk#5095). Proposals to split the blob per
  room have been open since 2020 (element-web#13243) and again in 2026
  (#31886). Every fix was a patch on top; the design was never replaced.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/3252 (2017: 200-400 ms UI lock on every event with IndexedDB)
  - https://github.com/element-hq/element-web/issues/3538 (2017: recurrence, 3-7 s stop-the-world saves)
  - https://github.com/matrix-org/matrix-js-sdk/pull/412 (move IndexedDB work to a worker)
  - https://github.com/matrix-org/matrix-js-sdk/pull/2392 (2022: overlapping persists, OOM while asleep)
  - https://github.com/matrix-org/matrix-js-sdk/pull/2569 (2022: don't load accumulator while persist in flight)
  - https://github.com/element-hq/element-desktop/issues/680 (white screen after sleep, renderer OOM)
  - https://github.com/matrix-org/matrix-js-sdk/issues/4961 (2025: saving sync response blocks main thread 2.5 s)
  - https://github.com/matrix-org/matrix-js-sdk/pull/5095 (2025: startup replay of accumulator 30-35 s)
  - https://github.com/element-hq/element-web/issues/13243 (2020: "use fine-grained storage, not one big blob", open)
  - https://github.com/element-hq/element-web/issues/31886 (2026: "sync accumulator should be split per room", open)
  - https://github.com/matrix-org/matrix-ios-sdk/issues/315 (iOS: re-encoding events instead of storing raw JSON)
- **Why architectural:** the persistence model (snapshot of global state vs
  incremental per-room transactional writes) fixes the cost curve of every
  sync, startup and memory budget. It cannot be swapped late without
  rewriting the store and every reader.
- **Fabric invariant:** each sync batch is written in one SQLite transaction
  whose size is proportional to the batch, on the store actor, never on the
  main actor. No code path serialises or loads O(account) data. Raw event
  JSON is stored as received (no re-encoding). Startup reads only what the
  first frame needs.
- **Regression test:** seed tuwunel with 1,000 joined rooms (scripted with
  matrix-nio), sync Fabric to steady state, then have the peer send 500
  events across 50 rooms. Assert with OSSignposter intervals that (a) no
  main-thread interval exceeds 16 ms during processing, (b) bytes written by
  the store for the batch are within 3x of the raw event bytes, (c) a
  process restart reaches the room list without reading more than the
  visible rooms' rows (count statements via the store's instrumentation).

## PERF-02. Decryption storms: decrypting everything, on the wrong thread, with per-event store I/O and retry loops

- **Severity / frequency:** critical, chronic (2017-2025). **ARCHITECTURAL.**
- **Symptom:** after login or launch the app is unusable for minutes:
  "all E2E history taking ~15 minutes to decrypt on launch"; the UI is "DoSed"
  so the user cannot even type the recovery passphrase; sync appears to hang
  when many messages are undecryptable; room list stutters under "decryption
  spam"; Element R spins at 100% CPU decrypting to-device messages.
- **Root causes (several, compounding):**
  1. Eager decryption of every event in an initial or catch-up sync, including
     long-read history, just to compute notifications and room previews
     (element-ios#4307: 2,179 decryptions, 12.4 s, on the main thread;
     element-ios#6240: 4,643 decryptions, 120 s, to fix "last message"
     previews).
  2. Per-event store round trips: one Megolm decrypt cost 30 ms because each
     fetched the inbound session from Realm; the cryptographic part was 0.1 ms
     (element-ios#6239).
  3. Retry-on-new-key implemented as scans or detached tasks:
     "messages are already being decrypted and will be retried" tight loops
     (element-web#13284); hydrogen re-attempted decryption per key with
     5-500 ms per key (hydrogen-web#248) and processed to-device after room
     events, forcing the retry path (hydrogen-web#247); matrix-rust-sdk
     spawned a detached task per key update (matrix-rust-sdk#4715).
  4. Backup bookkeeping that decrypted every stored session to mark a few as
     backed up (matrix-rust-sdk#2934, freezing Element R for 10 s every 2-5 s,
     element-web#26488).
- **Triggers:** new device login on a big account, key backup restore,
  rooms with many UTDs (lost keys), long offline periods, big to-device
  backlogs.
- **Affected:** Element Web legacy crypto (2017-2023), Element R (2023-2024),
  Element iOS (2021-2022), Element Android (element-android#2298, 30+ min to
  decrypt on opening a room), hydrogen (2021), rust-sdk (2023-2025).
- **Fix history and recurrence:** each client patched its own variant
  (skip decrypting messages older than the read receipt; Realm upgrade;
  `mark_inbound_group_sessions_as_backed_up`; long-lived retry task). The
  same symptom ("app frozen decrypting after login") reappeared with each new
  crypto stack: legacy JS 2020 (#13266), Element R 2023 (#26311, #32131),
  element-web#15994 open for 3.5 years.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/13266 (15 minutes to decrypt history on launch)
  - https://github.com/element-hq/element-web/issues/15714 (decryption spam at startup obliterates room list performance)
  - https://github.com/element-hq/element-web/issues/15994 (sync appears to hang with many undecryptable messages)
  - https://github.com/element-hq/element-web/issues/32131 (UI DoSed for 5 minutes decrypting after login)
  - https://github.com/element-hq/element-web/issues/13284 (retry tight loop, 5 minutes)
  - https://github.com/element-hq/element-web/issues/26311 (Element R 100% CPU decrypting to-device)
  - https://github.com/element-hq/element-web/issues/26488 (freezes ~10 s every 2-5 s while backing up keys)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/2934 (fix: stop decrypting all sessions to mark backup state)
  - https://github.com/element-hq/element-ios/issues/4307 (2,179 decryptions, 12.4 s on main thread at initial sync)
  - https://github.com/element-hq/element-ios/issues/6240 (4,643 decryptions to compute previews)
  - https://github.com/element-hq/element-ios/issues/6239 (30 ms per decrypt, 0.1 ms is crypto, rest store I/O)
  - https://github.com/element-hq/hydrogen-web/issues/247 (process room keys before megolm decryption in the same sync)
  - https://github.com/element-hq/hydrogen-web/issues/248 (re-attempting decryption on new key slow)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/4715 (one long-lived retry task instead of detached tasks)
- **Why architectural:** the order of the sync pipeline (to-device before
  room events), where decryption runs (actor/thread), the session cache, the
  "pending decryption by session id" index and the policy of what gets
  decrypted eagerly are all structural. Bolting laziness on later requires
  every consumer (room list, notifications, search) to cope with
  not-yet-decrypted events.
- **Fabric invariant:** within one sync batch, to-device messages and room
  keys are applied before room events are decrypted; decryption runs off the
  main actor with an in-memory LRU of inbound group sessions (no per-event
  store fetch); eager decryption is limited to (a) events that can produce a
  notification (newer than the user's read receipt) and (b) the latest
  displayable event per room for the room list; everything else decrypts on
  demand when displayed or indexed. Late-arriving keys trigger decryption
  through an index from session id to pending event ids, never a scan, never
  a polling loop.
- **Regression test:** nio sends 5,000 encrypted messages across 100 rooms;
  Fabric logs in fresh, then imports the room keys (backup restore via the
  vodozemac reference). Assert: main-thread intervals stay under 16 ms; the
  number of decrypt calls before first frame is at most 100 + notify-worthy
  events; after key import, only events of affected sessions are decrypted
  (count via instrumentation), and keystroke-to-glyph latency in the composer
  stays under 50 ms throughout.

## PERF-03. Request storms and feedback loops burn CPU, battery and server

- **Severity / frequency:** critical, recurrent (2017-2026). **ARCHITECTURAL**
  (needs a request coordinator and change-only observers from day one).
- **Symptom:** 100% CPU while idle; laptop fans; battery drain; tens of
  thousands of HTTP requests after a restart; hundreds of /event requests
  blocking startup for 20+ s; millions of to-device key requests; thumbnails
  re-requested every two seconds; offline back-pagination tight-looping.
- **Root causes:**
  - Observers emit on no-op changes and trigger the work that emits again:
    every /keys/query response re-emitted identity/device streams even
    without change; a UI listener reacted by querying again, 60 times per
    second (element-web#27165, fixed by matrix-rust-sdk#3442 after a hacky
    UI workaround matrix-react-sdk#12550).
  - No negative caching or backoff for failures: when Synapse stopped
    populating `failures` in /keys/query (synapse#17498), clients re-queried
    dead users on every sync forever (element-web#27867); Element X
    re-requests hundreds of users' keys (10 MB) on each launch because failed
    responses are not cached (element-x-ios#4102); Element Android retried a
    missing thumbnail every 2 s (element-android#4702).
  - No single-flight deduplication: duplicate GET /event and /relations
    calls by the tens of thousands (element-web#25395, #30348), redundant
    fetches of thread roots per listener (matrix-js-sdk#3463), four fetches of
    the same 4S default-key account data at launch (element-x-ios#4102).
  - Unbounded fan-out: on backup failure, Element Desktop emitted ~40,000
    `m.room_key_request`s (element-desktop#1571); 2017's "sending a message
    triggers download of unrelated device keys for minutes"
    (element-web#3588).
  - Loops not gated on connectivity: back-paginating offline "infinite-loops
    and chews 100% CPU" in 2015 (element-web#424) and "spasms badly" in 2025
    (element-x-ios#3839); infinite /sync loop every 2-3 s after a call
    (element-android#2163, 11,000 syncs per day).
- **Triggers:** dead federated servers in your device lists, server
  regressions in error fields, flaky networks, app restart, multiple
  listeners on the same entity, offline mode.
- **Affected:** all clients and both SDK generations, 2015-2026.
- **Fix history and recurrence:** each storm was fixed locally (cache this
  failure, add a flag, dedupe that call). The pattern recurred because there
  was no central place that owned request policy.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/27165 (/keys/query loop ~60/s in unverified sessions)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/3442 (fix: no stream items on no-op device changes)
  - https://github.com/matrix-org/matrix-react-sdk/pull/12550 (UI-side workaround for the tight loop)
  - https://github.com/element-hq/element-web/issues/27867 (100% CPU re-querying dead users every sync)
  - https://github.com/element-hq/synapse/issues/17498 (server stopped returning `failures`, triggering the loop)
  - https://github.com/element-hq/element-x-ios/issues/4102 (10 MB of /keys/query plus 4x 4S fetch at each launch)
  - https://github.com/element-hq/element-web/issues/25395 (tens of thousands of /relations and /event calls)
  - https://github.com/element-hq/element-web/issues/30348 (100+ /event requests blocking startup 20 s)
  - https://github.com/matrix-org/matrix-js-sdk/issues/3463 (redundant thread root fetches, listener leak)
  - https://github.com/element-hq/element-desktop/issues/1571 (~40,000 room key requests from one session)
  - https://github.com/element-hq/element-android/issues/4702 (missing thumbnail fetched every 2 s)
  - https://github.com/element-hq/element-web/issues/424 (2015: offline back-pagination infinite loop)
  - https://github.com/element-hq/element-x-ios/issues/3839 (2025: offline back-pagination spasm)
  - https://github.com/element-hq/element-android/issues/2163 (sync loop every 2-3 s, battery drain)
  - https://github.com/element-hq/element-web/issues/3588 (2017: send triggers minutes of unrelated key downloads)
- **Fabric invariant:** every outbound request goes through one coordinator
  that provides single-flight deduplication per resource key, a per-class
  concurrency cap and rate budget, negative caching with exponential backoff
  for failures (including per-remote-server failures in /keys/query), and
  suspension of non-sync classes while offline. Observable state publishes
  only on value change. No request is issued as a direct reaction to an
  event emitted by that request's own response.
- **Regression test:** behind a counting proxy in front of tuwunel: (1) idle
  for 10 minutes after sync: only /sync long-polls are seen; (2) add a user
  from an unreachable server to an encrypted room (proxy returns
  `failures`/timeouts): at most a bounded number of /keys/query per hour for
  that user; (3) proxy returns 500 for one thumbnail: at most 5 attempts per
  hour; (4) take the network down and scroll up: zero /messages requests
  until the network returns; (5) 3 views of the same event: one GET /event.

## PERF-04. Work on the keystroke path: crypto, store reads and O(N) autocomplete per key

- **Severity / frequency:** major, recurrent (2016-2026). **ARCHITECTURAL**
  (input pipeline isolation).
- **Symptom:** characters appear seconds after typing; keyboard lags while
  messages arrive; typing ":smile" and Tab hangs the app; tab-completing
  "@m" in a big room eats several cores; pasting 1 MB freezes the app and the
  draft is restored on restart so the room is unusable.
- **Root causes:**
  - The composer's keydown handler called `prepareToEncrypt()`, which called
    `getDevicesInRoom()` and started Megolm key sharing on every unhandled key,
    including shortcuts like the ⌘ in ⌘K (element-web#21612; discussion in
    #15476). Fixes: yield inside the CPU-bound loop and add cancellation
    (matrix-js-sdk#3035), stop calling it on keydown (matrix-react-sdk#10828),
    and ensure only one `shareRoomKeys` is in flight (matrix-js-sdk#3948).
  - Autocomplete computed matches synchronously over every emoji/member with
    no index, no cap and no cancellation (element-web#7105, #15649, #4080,
    #17182; invite search #813, #3713).
  - The draft was persisted synchronously and the editor re-processed the
    whole text on each edit (element-web#17496).
  - Unrelated main-thread work (sync processing, local echo) competing with
    the keyboard (element-ios#6812, #5906, #1315).
- **Affected:** Riot/Element Web 2016-2026, Element iOS 2017-2022.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/21612 (keydown blocked seconds by getDevicesInRoom)
  - https://github.com/matrix-org/matrix-js-sdk/pull/3035 (reduce Megolm blocking, add cancellation)
  - https://github.com/matrix-org/matrix-react-sdk/pull/10828 (stop calling prepareToEncrypt on keydown)
  - https://github.com/matrix-org/matrix-js-sdk/pull/3948 (only one shareRoomKeys in flight)
  - https://github.com/element-hq/element-web/issues/7105 (hang on :smile + Tab)
  - https://github.com/element-hq/element-web/issues/15649 (UI freezes computing emoji completions)
  - https://github.com/element-hq/element-web/issues/17182 (tab completion with many candidates eats cores)
  - https://github.com/element-hq/element-web/issues/17496 (1 MB paste freezes; draft makes it a loop)
  - https://github.com/element-hq/element-web/issues/25713 (composer lag after days of uptime)
  - https://github.com/element-hq/element-ios/issues/6812 (keyboard lag while sending/receiving)
  - https://github.com/element-hq/element-ios/issues/5906 (battery drain and slow typing)
  - https://github.com/element-hq/element-web/issues/813 (2016: invite search freezes UI)
- **Fabric invariant:** the composer's input path (NSTextView editing,
  `textDidChange`) performs no store access, no crypto, no network and no
  work proportional to room size. Autocomplete queries run on precomputed
  indexes off the main actor, are cancelled by the next keystroke, and return
  a capped result set. Pre-sharing room keys is triggered by an explicit
  "user started composing in room X" signal debounced to at most once per
  room per N seconds, never by key events, and runs at lower priority than
  sends. Drafts are saved debounced and off-main, with a size cap.
- **Regression test:** UI harness drives the composer with synthetic
  `insertText:` at 30 keys/s in a room with 10,000 members (seeded) and a
  2,000-emoji custom pack while nio floods 50 events/s into another room.
  Assert per-keystroke main-thread time p99 < 8 ms and no store/crypto
  signpost intervals start on the main thread. Paste 1 MB of text: UI stays
  responsive; restart; the draft loads without a hang.

## PERF-05. Idle CPU and battery burnt by invisible or decorative rendering and timers

- **Severity / frequency:** major, recurrent (2015-2026). **ARCHITECTURAL**
  (rendering and animation policy).
- **Symptom:** the app uses 7-70% CPU or a full GPU core while idle or
  merely visible; CPU drops to zero when minimised; fans spin; 180% CPU from
  read-receipt animations during a talk; the mouse cursor flickers between
  arrow and hand in a tight loop locking the browser.
- **Root causes:** animations that keep running for invisible views (CSS
  animation on hidden "new thread" dots; typing indicators; read receipt
  avatars "flying"); spinners implemented as continuously repainting
  animations; expensive compositing effects (backdrop blur behind the room
  list); hover handlers that toggle layout and re-trigger hover; timers that
  wake the process even in a background tab. In Electron, a framework bug
  using private AppKit API made WindowServer unresponsive on macOS 26
  (element-desktop#2612).
- **Affected:** Element Web/Desktop 2015-2026 on all OSes, including macOS
  (element-web#32072, 7-8% idle on macOS 15).
- **Fix history and recurrence:** each regression was found by users and
  reverted or patched (disable blur, hide dot, remove animation). The same
  shape recurred seven times in ten years because no test measured idle CPU.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/329 (2015: CSS spinner chews 100% CPU)
  - https://github.com/element-hq/element-web/issues/1315 (2016: typing animation maxes a core)
  - https://github.com/element-hq/element-web/issues/16397 (2021: read receipt animations 180% CPU)
  - https://github.com/element-hq/element-web/issues/21793 (2022: invisible animated dot, 10% idle CPU)
  - https://github.com/element-hq/element-web/issues/18730 (2021: room list blur makes app laggy)
  - https://github.com/element-hq/element-web/issues/19013 (2021: 5 FPS with room list background blur)
  - https://github.com/element-hq/element-web/issues/32256 (full core while app is visible, zero when minimised)
  - https://github.com/element-hq/element-web/issues/21147 (100% CPU, cursor flicker loop)
  - https://github.com/element-hq/element-web/issues/20960 (cursor flashing tight loop locks browser)
  - https://github.com/element-hq/element-web/issues/29682 (constant wakeups in a background tab)
  - https://github.com/element-hq/element-web/issues/32072 (macOS: 7-8% CPU idle)
  - https://github.com/element-hq/element-web/issues/32107 (60-70% CPU idle after sync)
  - https://github.com/element-hq/element-desktop/issues/2612 (Electron private-API bug degrades macOS 26 over a day)
  - https://github.com/element-hq/riot-android/issues/616 (2016: battery life, polling transport)
- **Fabric invariant:** when the window is occluded, minimised, or the app
  is idle, no animation or display link runs and no timer fires more often
  than the sync long-poll; animations exist only for visible layers, stop
  when their view leaves the window, and honour Reduce Motion. No backdrop
  blur over scrolling content. No private API or swizzling. Average idle CPU
  below 0.5% and idle wakeups below a fixed budget, measured in CI.
- **Regression test:** launch Fabric against tuwunel with a seeded account
  (1,000 rooms, unread badges, typing users, read receipts streaming from a
  nio peer); after 2 minutes, sample `task_info(TASK_POWER_INFO)` wakeups and
  `proc_pid_rusage` CPU time for 5 minutes with the window (a) frontmost and
  static, (b) occluded, (c) minimised. Assert CPU < 0.5% in (b) and (c) and
  < 2% in (a); assert zero CAAnimations attached to layers outside visible
  bounds (walk the layer tree in a debug hook).

## PERF-06. Per-event UI fan-out and O(N) re-sorts instead of coalesced diffs

- **Severity / frequency:** major, chronic (2015-2025). **ARCHITECTURAL**
  (model-to-UI update pipeline).
- **Symptom:** joining or viewing a big room freezes for tens of seconds;
  presence updates lock the UI for 100-500 ms; the room list reorders in a
  visible "spasm", stutters at 10 fps while scrolling, or takes 5-10 s to
  appear; one power-level change refreshes every room tile; a sync with 54k
  membership events never finishes processing on Android.
- **Root causes:** every model event was dispatched individually to the UI,
  which re-rendered or re-sorted in full: state reprocessing with a
  forceUpdate per event (element-web#1969), a refresh per `roomstate.member`
  event (element-web#3856), member list sorted once per member event
  (element-web#7163), DM map recomputed per update (element-web#2343).
  Element X repeated it in a new form: room objects recreated on each sync
  update and `Invalidated`/`Filled` diffs re-emitted on foreground even when
  nothing changed (matrix-rust-sdk#2161); local sorting applied incrementally
  so users watched intermediate orderings (element-x-ios#3009) and scrolling
  stuttered while subscriptions updated (element-x-ios#3035).
- **Triggers:** big rooms (Matrix HQ, bridged rooms), spam waves of joins,
  power-level changes in rooms with many members, returning to the app after
  a while, large accounts.
- **Affected:** Riot Web 2015-2018, Element Web new room list 2020 and 2024
  rewrites (element-web#28606, #32860), Element X iOS 2023-2025, Element
  Android (element-android#5162).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/206 (2015: presence update locks up member list)
  - https://github.com/element-hq/element-web/issues/1969 (2016: joining HQ freezes Chrome, forceUpdate per state event)
  - https://github.com/element-hq/element-web/issues/3856 (2017: refresh per member event causes CPU churn)
  - https://github.com/element-hq/element-web/issues/7163 (2018: member list sorted once per member event)
  - https://github.com/element-hq/element-web/issues/2343 (2016: DMRoomMap 4x regression)
  - https://github.com/element-hq/element-web/issues/14639 (2020: 30 ms full-screen layout on every key press)
  - https://github.com/element-hq/element-web/issues/14574 (room switch 1.2 s from forced layouts)
  - https://github.com/element-hq/element-web/issues/28606 (2024: room list scrolling lag regression)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2161 (room objects recreated, spurious Invalidated/Filled diffs)
  - https://github.com/element-hq/element-x-ios/issues/3009 (spasm of re-sorting on launch)
  - https://github.com/element-hq/element-x-ios/issues/3035 (room list scroll stutters to 10 fps)
  - https://github.com/element-hq/element-x-ios/issues/2994 (room list 5-10 s to appear, 10 s to filter)
  - https://github.com/element-hq/element-android/issues/5162 (54k membership events, sync never completes, refetch loop)
- **Fabric invariant:** the store emits per-batch change sets; the
  presentation layer coalesces them per display frame into minimal,
  stable-identity diffs (insert/delete/move/update by id). One sync batch
  produces at most one UI transaction per visible list. Room list ordering
  is maintained incrementally (ordered index keyed by sort key; O(log n) per
  changed room) and applied atomically after a catch-up, not row by row.
  Cell content updates only when the row's own data changed.
- **Regression test:** nio scripts 5,000 joins/leaves into a room Fabric has
  open, delivered in one sync (stop Fabric's network at the proxy, then
  release). Assert: one diff application per list for that batch, main
  thread < 16 ms per frame, member list correct. Second test: 1,000-room
  account, change 200 rooms' recency in one batch: the room list applies one
  atomic reorder; per-frame time stays under budget while scrolling.

## PERF-07. N+1 store queries, per-item boundary crossings and missing indexes

- **Severity / frequency:** major, recurrent (2018-2025). **ARCHITECTURAL**
  (query layer and concurrency boundaries).
- **Symptom:** a 10k-member list takes 10-12 s to appear after the HTTP
  response; computing room-list previews is slow; read receipts freeze the
  UI; Android pagination is visibly slower than iOS; a relations query runs
  3-4 s on average and once 14 minutes.
- **Root causes:** list APIs implemented as "get ids, then fetch each item":
  `get_member` per user, each doing 4 store reads (member event, presence,
  profile, display-name ambiguity) (matrix-rust-sdk#1979), and a member
  lookup per room to build each preview (matrix-rust-sdk#2535); every item
  crossed the Rust/Kotlin/Swift FFI boundary separately (element-x-android
  #2322, #4391); read receipts fetched per cell on the main thread
  (element-ios#1899); a settings lookup per hidden event per render
  (element-web#21740); SQLite queries without supporting indexes
  (matrix-rust-sdk#5572 fixed by #5579 with a 75%+ speedup and the 14-minute
  outlier).
- **Affected:** Element X iOS/Android and rust-sdk 2023-2025; Element iOS
  2018; Element Web 2022.
- **Fix history:** batched store reads (matrix-rust-sdk#2021), fewer FFI
  calls and plain-data exports (matrix-rust-sdk#2523, #3074,
  element-x-android#2322, #2274 cached members first and paginated), indexes
  added after a rageshake (matrix-rust-sdk#5579). Each was found by users.
- **Evidence:**
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1979 (10k members: 10 s spent in per-member store reads)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/2021 (batch store requests for get_members)
  - https://github.com/element-hq/element-x-android/pull/2322 (faster member list by avoiding many FFI calls)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/3074 (export plain data to avoid FFI calls)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2535 (latest_event slow: member lookup per room)
  - https://github.com/element-hq/element-ios/issues/1899 (read receipts query per cell on main thread)
  - https://github.com/element-hq/element-web/issues/21740 (settings store hit per hidden event per render)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/5572 (find_event_relations 3-4 s, max 843 s)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/5579 (indexes for related events)
  - https://github.com/element-hq/element-x-android/issues/4391 (pagination slower than iOS, partly FFI)
- **Why architectural:** Fabric's actors play the role of the FFI boundary:
  an `await` per row across actor isolation has the same shape as an FFI call
  per row. The API shape (batch vs per-item) and the schema's indexes must be
  set before UI code depends on them.
- **Fabric invariant:** every list-producing store API returns a page in one
  query and one actor hop; display-name disambiguation is precomputed and
  maintained incrementally in the store; renders never await per row. Every
  SQL statement used at runtime has a plan without full scans of event,
  member or receipt tables, checked by a test.
- **Regression test:** (1) seed a room with 10,000 members (tuwunel admin
  API or scripted joins): first member page renders < 100 ms after data is
  local. (2) A test enumerates all prepared statements from the statement
  cache and runs `EXPLAIN QUERY PLAN` against a seeded database, failing on
  `SCAN` of large tables. (3) A microbenchmark of relations lookup at 1M
  events stays under a fixed budget.

## PERF-08. Hidden-event floods and huge histories make rooms unopenable or un-scrollable

- **Severity / frequency:** major, chronic (2016-2025, still open).
  **ARCHITECTURAL** (timeline pagination model).
- **Symptom:** opening a room with thousands of membership changes, bot
  location updates or call signalling events hangs or loops; the composer
  freezes on each key in such rooms; back-pagination never reaches real
  messages; Element X shows "beginning of the room" and never loads history;
  a room where all /messages are redactions gets stuck.
- **Root causes:** pagination counted raw events (fixed page of 20) while the
  UI needed visible items, so the client paginated repeatedly through
  invisible events (element-web#2020, #7015, #22080, element-meta#1339);
  per-event work (settings lookups, MELS grouping) scaled with hidden events
  (element-web#21740, #24480); Element X's timeline mis-handled pages with no
  displayable events (element-x-ios#3476, matrix-rust-sdk#5600). Collapsing
  logic in the UI layer rather than the model.
- **Triggers:** spam join waves, bridged rooms, location-sharing bots, Element
  Call signalling, rooms with purged or redacted history.
- **Affected:** Riot Web 2016, Element Web 2018-2023, Element X 2024-2025.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/2020 (2016: invisible events, infinite pagination crashes browser)
  - https://github.com/element-hq/element-web/issues/7015 (2018: opening a large room pages in millions of events)
  - https://github.com/element-hq/element-web/issues/22080 (3,000+ hidden location events bring the client to its knees)
  - https://github.com/element-hq/element-meta/issues/1339 (flood of member spam makes scrollback unusable, open)
  - https://github.com/element-hq/element-web/issues/24480 (10k hidden events: slow open, freeze per keypress)
  - https://github.com/element-hq/element-x-ios/issues/3476 (can't backpaginate past call signalling)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/5600 (stuck when all /messages are redactions)
  - https://github.com/element-hq/element-ios/issues/5701 (slow pagination in large rooms)
  - https://github.com/element-hq/element-x-ios/issues/1771 (entering room slow after backpaginating a lot)
- **Fabric invariant:** back-pagination targets a number of visible timeline
  items, adapts the page size, uses a lazy-loading filter that excludes
  types Fabric never displays where the spec allows, and collapses runs of
  hidden or membership events into single model nodes. Time and memory to
  open a room are independent of total history and hidden-event count. The
  number of requests per scroll gesture is capped, with a visible "loading"
  state when the cap is hit.
- **Regression test:** nio seeds a room with 20,000 membership changes and
  2,000 location beacons between two real messages. Fabric opens the room
  and scrolls up: assert the older real message becomes visible within a
  request budget (e.g. at most 25 /messages calls with the maximum page
  size), no frame over 16 ms, composer latency unaffected.

## PERF-09. Head-of-line blocking in crypto: sends in small rooms wait behind big rooms

- **Severity / frequency:** major, chronic (2017-2023). **ARCHITECTURAL**
  (crypto work scheduling).
- **Symptom:** "Encrypting your message..." for 30-120 s or minutes; a
  message in a 100-device room took 96 s because it waited behind a
  pre-emptive key share to a 1,000-device room the user had merely switched
  to.
- **Root cause:** one serial crypto queue for all rooms; key sharing to all
  devices of a room was a large unit of work (claim OTKs, establish Olm
  sessions, send to-device) that blocked unrelated rooms; pre-sharing was
  triggered by key presses (PERF-04); concurrent `shareRoomKeys` calls were
  possible (matrix-js-sdk#3948).
- **Affected:** Element Web legacy crypto 2017-2023; partly addressed by
  Element R.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/15476 (60 s to send in a room with 1,000 devices; HOL blocking analysis)
  - https://github.com/element-hq/element-web/issues/18155 (minutes to send in a ~500-device room)
  - https://github.com/element-hq/element-web/issues/24153 (stuck or very slow at "Encrypting your message")
  - https://github.com/element-hq/element-web/issues/16043 (e2ee slow in massive rooms, chronic)
  - https://github.com/matrix-org/matrix-js-sdk/pull/3948 (only one shareRoomKeys in flight)
- **Fabric invariant:** crypto operations are scheduled per room with
  priorities (user send > key share for a pending send > speculative
  pre-share > backup upload); work for one room never blocks another room's
  send; Olm session setup and OTK claims are batched across devices; a send's
  latency depends on the number of devices without a session, not the total.
- **Regression test:** room A with 300 devices (nio scripted devices with
  vodozemac accounts) and room B with 2; trigger a key share in A, then send
  in B: B's event reaches tuwunel within 1 s. Send in A with all sessions
  established: completes in bounded time independent of device count.

## PERF-10. Platform calls that block the main thread (notifications, store open, synchronous waits)

- **Severity / frequency:** major, recurrent (2017-2026). Local per call
  site, but the policy is architectural.
- **Symptom:** the app freezes whenever a message arrives (traced to the
  notification path); a "noisy" notification freezes the desktop app; total
  freeze when no notification daemon is running; Android ANRs from opening
  Realm on the main thread; a sliding-sync channel filling up blocks the main
  thread indefinitely.
- **Root causes:** synchronous OS notification APIs on the UI thread
  (element-web#32396, #3408, #8279, #31593, #32599); crypto store opened on
  the main thread (element-android#4370); `runBlocking` in UI code
  (element-x-android#6108; element-android#5592 added `runBlocking` around
  decryption because Realm instances are thread-local); bounded channels
  whose producer is the UI
  (element-x-ios#998); starting the sync service on the UI dispatcher
  (element-x-android#4133).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/32396 (2017: complete freeze with no notification daemon)
  - https://github.com/element-hq/element-web/issues/3408 (noisy notification freezes app)
  - https://github.com/element-hq/element-web/issues/31593 (2025: freeze on every incoming message, tied to notifications)
  - https://github.com/element-hq/element-android/pull/4370 (crypto store access off the main thread to fix ANRs)
  - https://github.com/element-hq/element-x-ios/pull/998 (range requests overflow a channel and block main thread)
  - https://github.com/element-hq/element-x-android/pull/6108 (remove runBlocking from UI node)
  - https://github.com/element-hq/element-x-android/pull/4133 (start/stop SyncService off the UI dispatcher)
- **Fabric invariant:** the main actor never performs file, database,
  network, keychain, or UserNotifications calls synchronously; all such calls
  are `async` on dedicated actors; bounded queues never block a main-actor
  producer (they drop or coalesce). A debug and test-mode hang detector
  reports any main-thread stall over 100 ms with a stack.
- **Regression test:** inject a notification-poster test double that blocks
  for 5 s and a keychain double that blocks for 3 s; send messages from nio;
  assert the UI keeps responding (synthetic keystrokes rendered within 50 ms)
  and the hang detector reports nothing.

## PERF-11. Logging and diagnostics that slow the app (or fill the disk)

- **Severity / frequency:** major, recurrent (2017-2026). Local, but
  relevant to Fabric's logging requirement.
- **Symptom:** console spam makes startup take over a minute; a single
  WebView console line allocates 400 MB and OOMs Element X Android; a desktop
  app writes 50 GB to syslog during a network outage; rageshake log upload
  crashes Chrome; Element Call fails once logs exceed the IndexedDB quota.
- **Root causes:** info-level logging inside per-event loops (dispatcher
  "handling action" per receipt/timeline event, element-web#33449); building
  log strings eagerly; unbounded message sizes (element-x-android#7276);
  retry loops logging each failure (element-web#22939); custom log stores
  without caps (element-call#906). matrix-rust-sdk repeatedly downgraded
  noisy logs (matrix-rust-sdk#4747, #4628).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/33449 (console spam makes startup take over a minute)
  - https://github.com/element-hq/element-x-android/issues/7276 (one 400 MB log line OOMs the app)
  - https://github.com/element-hq/element-web/issues/22939 (syslog filled to 50 GB)
  - https://github.com/element-hq/element-call/issues/906 (logs exceed IndexedDB quota, app unusable)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/4747 (reduce log verbosity in hot functions)
  - https://github.com/element-hq/element-x-ios/issues/1529 (perf markers did not reflect what users see)
- **Fabric invariant:** per-event and per-row code logs only at `.debug`
  with `Logger`'s lazy interpolation; info-and-above volume per sync batch is
  bounded by a constant; any interpolated user or server value is truncated
  (e.g. 1 KB); retry loops log state transitions, not attempts. Signposts
  mark user-visible intervals (first room list paint, room open, send to
  echo), not internal steps only.
- **Regression test:** process a 10,000-event sync; read back entries via
  `OSLogStore` for the subsystem: info+ entries < N, no entry > 4 KB, no
  secrets (existing logging tests). Run with the network down for 10
  minutes: log volume stays under a budget.

## PERF-12. Slow servers and slow federation surfaced as frozen or failed UI

- **Severity / frequency:** major, chronic (2015-2026). Partly
  architectural (timeouts and progress model).
- **Symptom:** joins over federation take minutes and the client gives up or
  shows an endless spinner; /members takes 30+ s on Matrix HQ so the member
  list never loads; a Synapse regression made sync 2 minutes slower; large
  responses take 8 minutes to transmit; a 5 s /versions timeout makes login
  impossible on a slow link; space hierarchies take tens of seconds.
- **Root causes (client side):** single fixed timeouts, often on total
  duration; blocking UI on a request; giving up instead of continuing in the
  background; using the most expensive endpoint (/members rather than
  /joined_members) on the critical path.
- **Evidence:**
  - https://github.com/element-hq/element-meta/issues/1383 (slow joins lead to poor UX)
  - https://github.com/element-hq/element-web/issues/15164 (room joins should not give up on timeout)
  - https://github.com/element-hq/synapse/issues/16872 (/members > 30 s for Matrix HQ; client times out)
  - https://github.com/element-hq/synapse/issues/18738 (server regression: sync 2 minutes slower)
  - https://github.com/element-hq/synapse/issues/17722 (36 MB responses take 8 minutes to send)
  - https://github.com/element-hq/element-web/issues/32718 (/versions timeout of 5 s blocks login)
  - https://github.com/element-hq/element-meta/issues/616 (space hierarchy load and search take tens of seconds)
  - https://github.com/element-hq/element-web/issues/518 (2015: takes ages to recover from server outages)
- **Fabric invariant:** every long operation (join, member load, hierarchy,
  initial sync, upload) is a background job with progress, cancellation and
  an inactivity-based timeout, continuing after the view that started it is
  gone; the UI never blocks on a request; cheaper endpoints (joined_members,
  lazy-loaded members) are used for first paint.
- **Regression test:** proxy delays /join by 90 s and /members by 45 s:
  Fabric shows a "joining" state, stays interactive, and completes; navigating
  away and back shows the joined room. Proxy trickles a 20 MB response at
  50 KB/s: the request is not cancelled while bytes keep arriving.

## PERF-13. Performance regressions shipped because nothing measured user-visible latency

- **Severity / frequency:** major, recurrent (every year). **Process and
  architecture** (instrumentation must exist in the design).
- **Symptom:** "launch time has regressed 20x" found by a user, not CI;
  perf dashboards claimed launch time was flat while it regressed from
  200 ms to 4 s; Element Web performance regressions labelled X-Regression
  every year since 2016.
- **Root cause:** perf markers measured internal milestones, not what the
  user sees; no CI gate; features (fuzzy search, room cache, backup) merged
  without budgets.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/1529 (markers didn't reflect what users see; regressions invisible)
  - https://github.com/element-hq/element-x-ios/issues/1509 (launch 200 ms to 4 s, 20x regression)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2427 (fuzzy search regressed startup)
  - https://github.com/element-hq/element-x-ios/issues/2062 (sync times regressed, not caught by perf jig)
  - https://github.com/element-hq/element-web/issues/9646 (2019: startup performance degraded again)
  - https://github.com/element-hq/element-web/issues/4997 (2017: long-term slowdowns in room switching)
  - https://github.com/element-hq/element-web/issues/8059 (2019: performance regression)
- **Fabric invariant:** budgets exist for cold launch to interactive room
  list, room open to first content, keystroke to glyph, send to local echo,
  sync batch processing, and idle CPU; each is measured with OSSignposter at
  the user-visible point and enforced by the benchmark harness with a fixed
  seeded account; a regression over threshold fails the build.
- **Regression test:** the benchmark suite itself: seeded tuwunel account
  (2,000 rooms, 100k events), run each scenario 10 times, compare p50/p95 to
  committed baselines.

## PERF-14. Room switching and opening a timeline are slow (and get slower)

- **Severity / frequency:** major, chronic (2016-2026). **ARCHITECTURAL**
  (timeline construction and caching).
- **Symptom:** switching rooms got 2-3x slower between releases (2016);
  lag switching between 1:1 chats (2017); room switch takes 1.2 s on a big
  room list because of forced layouts restoring scroll state (2020); a
  spinner appears when switching to a room already in memory (2022); in
  Element X tapping a room lags 100-200 ms while timeline items are computed
  on the main thread; on Android rooms take several seconds to open and get
  slower over days; in 2026 a click in the redesigned room list isn't even
  acknowledged until the timeline finishes loading.
- **Root causes:** building the timeline view model synchronously on
  selection (decrypting, grouping, computing items on the main thread,
  element-x-ios#1760); forced layout reads during scroll restoration
  (element-web#14574); timeline objects created eagerly on every room lookup
  and not cached after the SDK removed its cache (element-x-android#3186);
  leaked native room handles (MEM-03); selection feedback coupled to data
  readiness (element-web#32574).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/720 (2016: switching rooms 2-3x slower)
  - https://github.com/element-hq/element-web/issues/4960 (2017: lag switching between 1:1 chats)
  - https://github.com/element-hq/element-web/issues/4255 (2017: opening a room scrolled into the past 2x slower)
  - https://github.com/element-hq/element-web/issues/14574 (room switch 1.2 s: forced layouts restoring scroll)
  - https://github.com/element-hq/element-web/issues/23968 (spinner switching between rooms already in memory)
  - https://github.com/element-hq/element-x-ios/issues/1246 (100-200 ms lag navigating to timeline)
  - https://github.com/element-hq/element-x-ios/pull/1760 (fix: stop computing timeline items on main thread)
  - https://github.com/element-hq/element-x-android/pull/3186 (timeline initialised on every room lookup; add LRU)
  - https://github.com/element-hq/element-web/issues/32574 (2026: click not acknowledged until timeline loads)
- **Fabric invariant:** selecting a room acknowledges the click in the same
  frame (selection highlight, header from the room summary); the timeline
  shows the last cached window from the database (pre-laid-out where
  possible) within a fixed budget, independent of history size; recently
  opened timelines are kept warm in a small LRU with bounded memory; scroll
  position restoration uses stored anchors (event id plus offset), never
  layout reads of the whole list.
- **Regression test:** with a seeded account, alternate between 20 rooms
  (including a 100k-event room) 200 times via the harness: p95 time from
  selection to first timeline frame under 50 ms for warm rooms and 150 ms for
  cold rooms; memory stays bounded (MEM-03 test).

## PERF-15. Ephemeral data (presence, receipts, typing) processed like timeline data, and presence feedback loops

- **Severity / frequency:** major, recurrent (2015-2025). **ARCHITECTURAL**
  (separate, coalesced handling of ephemeral streams).
- **Symptom:** presence updates in Matrix HQ locked the UI for 100-500 ms
  each (2015); read receipts loaded per room on the main thread at 170 ms each
  froze iOS; read-receipt animations consumed 180% CPU; typing
  notifications stuck on, or pushed messages out of view; in 2024 Element
  clients flooded servers with ~15 /sync requests per second per client when
  presence was enabled, and server admins had to disable presence (Synapse
  added presence rate limiting in response).
- **Root causes:** ephemeral events dispatched individually through the same
  pipeline as timeline events, with per-event UI work and storage; presence
  set via `set_presence` on each /sync by multiple devices of the same user,
  so each device's sync woke the other's and returned immediately, and the
  client re-polled at once with no minimum interval or backoff for empty
  responses.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/206 (2015: presence updates lock up the member list)
  - https://github.com/element-hq/element-ios/issues/4839 (read receipts loaded on main thread freeze UI)
  - https://github.com/element-hq/element-ios/issues/1899 (read receipts processing slows UI)
  - https://github.com/element-hq/element-web/issues/16397 (read receipt animations 180% CPU)
  - https://github.com/element-hq/element-web/issues/2456 (stuck typing notifications)
  - https://github.com/element-hq/element-web/issues/9205 (typing notification scrolls messages out of view)
  - https://github.com/element-hq/synapse/issues/16843 (presence change storm: clients spam /sync)
  - https://github.com/element-hq/synapse/pull/18000 (server fix: rate-limit presence updates)
  - https://github.com/element-hq/synapse/issues/13901 (server RAM exhausted with presence enabled)
- **Fabric invariant:** presence, typing and receipt updates are merged into
  per-room/per-user latest-value maps and published to the UI at most once
  per frame (presence at most once per second); they never cause timeline
  re-layout of message rows (receipt and typing indicators live in separate,
  fixed-size elements); Fabric sends a stable presence (one value per
  account from the owning process, changed only on real activity change); the
  sync loop enforces a minimum interval and backoff when consecutive
  responses return immediately with no new data.
- **Regression test:** log a nio peer into the same account as a second
  device that sets the opposite presence on every sync; Fabric's /sync rate
  (counted at the proxy) stays below a threshold (e.g. < 1/s sustained). Stream 50 receipts and 20 typing changes per second into the
  open room: no main-thread frame over budget, timeline rows not re-laid out.

---

## Cross-references

- Memory growth over uptime (rooms getting slower after days, leaked
  listeners) is MEM-03 in memory-and-resource-usage.md.
- Startup critical-path contention and launch-time budgets are STARTUP-02/03.
- Search and room-filter latency are SEARCH-07.
- Voice-message decoding freezes are MEM-02 and MEDIA-07.
