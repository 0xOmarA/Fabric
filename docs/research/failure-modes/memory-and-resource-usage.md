# Failure modes: memory and resource usage

Scope: RAM growth and leaks, out-of-memory crashes, per-process memory
limits (notification extensions, which map to Fabric's background agent),
buffering of large media, disk growth and disk-full handling, and resource
lifecycles (subscriptions, handles, tasks). CPU is in
performance-latency-cpu.md; storage correctness and migrations belong to the
storage domain and are only referenced where they are driven by resource
exhaustion.

## Overview

The digest matched 1,102 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 256 | matrix-react-sdk | 42 |
| matrix-rust-sdk | 217 | riot-android | 36 |
| element-android | 119 | matrix-ios-sdk | 32 |
| synapse | 94 | element-desktop | 27 |
| element-x-android | 63 | element-call | 21 |
| matrix-js-sdk | 59 | sliding-sync | 13 |
| element-ios | 52 | hydrogen-web | 11 |
| element-x-ios | 46 | element-meta 6, MAS 6, vodozemac 2 | |

By year: 2015=7, 2016=30, 2017=67, 2018=32, 2019=65, 2020=94, 2021=88,
2022=120, 2023=193, 2024=155, 2025=138, 2026=113.

(The digest's `leak` pattern also catches privacy "leaks"; those were
excluded from this analysis and belong to security-privacy.)

What dominates, and how it evolved:

- 2015-2018: the web client held the entire account in the JS heap.
  "Riot-web is very greedy on RAM (and can make chrome crash)" collected 67
  comments (element-web#3307); heap leaks made long-lived tabs crawl or wedge
  after a night's sleep (#2647, #2951); riot-android lost its whole store when
  an OOM hit during a save (riot-android#540).
- 2019-2022: lazy-loading members and the sync accumulator reduced startup
  heap, but memory still grew with uptime and account size (192k MatrixEvent
  and 157k RoomMember objects after viewing three rooms, element-web#22119);
  Element Desktop white-screened overnight because the renderer OOMed while
  the laptop slept (element-desktop#680). Element Android's Realm database
  grew to gigabytes and was compacted only on cold launch, which some builds
  never did (element-android#5244). Voice messages began to OOM the client.
- 2023-2026: Element X introduced a strict new constraint (the iOS
  notification extension's ~24 MB limit) and immediately leaked 6-9 MB per
  push, silently dropping notifications (element-x-ios#1243, #1923). The
  rust-sdk accumulated memory and disk issues (initial sync using 4 GB,
  matrix-rust-sdk#1378; WAL files not shrinking, #6114; unbounded media cache,
  element-x-ios#2998; Arc cycles preventing client drop, #6573). Element Web
  still OOMs from voice-message waveforms (element-web#26239, open since
  2023, and element-desktop#2765 at 6.4 GB in 2026).

Fabric's background agent is the direct analogue of the iOS notification
extension, except it is long-running: any per-event leak accumulates without
bound, and it must stay "light" by requirement.

---

## MEM-01. Resident memory proportional to the whole account (rooms, members, receipts, events)

- **Severity / frequency:** critical, chronic (2017-2026). **ARCHITECTURAL.**
- **Symptom:** gigabytes of RAM; OOM on launch; browser tabs unloaded or
  killed by earlyoom; 4 GB allocation failures on reload for large accounts;
  memory keeps rising slowly for days even when idle.
- **Root cause:** the client model is an in-memory replica of the account:
  every room's full state, every loaded member, all read receipts and the
  accumulated sync response stay resident, and nothing is evicted.
  Lazy-loaded members were never flushed once loaded (element-web#25264:
  418k RoomMember objects, 158k from the accumulator alone); read receipts
  were retained indefinitely (element-web#27298); the rust-sdk deserialised
  whole initial-sync responses into memory (matrix-rust-sdk#1378: RSS
  climbing to 4 GB; #1280: 331 MB after initial sync for a headless client).
  On iOS the notification extension OOMed while loading the file-based sync
  store (element-ios#3957).
- **Triggers:** many rooms, big rooms, long uptime, initial sync, the
  laptop sleeping during a persist (MEM-07).
- **Affected:** Riot/Element Web and Desktop 2017-2026, matrix-ios-sdk 2021,
  rust-sdk 2022-2023.
- **Fix history and recurrence:** lazy loading (2018), sync accumulator
  tweaks, Sled cache limits (matrix-rust-sdk#1471). None bounded the working
  set; issues filed in 2017, 2018, 2021, 2022, 2023 and 2024 describe the same
  growth.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/3307 (2017: very greedy on RAM, crashes Chrome)
  - https://github.com/element-hq/element-web/issues/5660 (2017: 1.2 to 2 GB on an 820-room account)
  - https://github.com/element-hq/element-web/issues/6212 (2018: OOMing on launch)
  - https://github.com/element-hq/element-web/issues/19314 (2021: 50% chance of OUT_OF_MEMORY on reload)
  - https://github.com/element-hq/element-web/issues/22119 (192k MatrixEvent, 157k RoomMember after viewing 3 rooms)
  - https://github.com/element-hq/element-web/issues/25264 (non-LL members never flushed; 1.3 GB heap idle)
  - https://github.com/element-hq/element-web/issues/27298 (read receipts retained forever by sync accumulator)
  - https://github.com/element-hq/element-web/issues/23788 (excessive memory on 3 GB devices; killed by earlyoom)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1378 (initial sync RSS to ~4 GB)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1280 (331 MB after initial sync, headless)
  - https://github.com/element-hq/element-ios/issues/3957 (NSE OOM in sync response file store)
- **Why architectural:** whether the authoritative model lives in memory or
  in the database (with memory as a bounded cache) decides every API, every
  view model and every concurrency boundary.
- **Fabric invariant:** the database is the model; memory holds only the
  working set (visible rooms' rows, open timelines' windows, LRU caches with
  byte caps). Resident memory is independent of the number of rooms,
  members and receipts. Sync responses are parsed and applied room by room
  (streaming or per-room slices), never held whole.
- **Regression test:** tuwunel account with 2,000 joined rooms, 20 of them
  with 5,000 members (seeded via scripts), plus a nio peer streaming receipts.
  After initial sync and after 1 hour of incremental sync: app RSS below a
  budget (e.g. 200 MB) and agent RSS below 40 MB; RSS after opening and
  closing 100 rooms returns to within 10% of the starting value.

## MEM-02. Timeline and media work proportional to loaded history, not to what is visible (voice messages, images)

- **Severity / frequency:** critical, recurrent (2016-2026, still open).
  **ARCHITECTURAL** (timeline virtualisation and media pipeline).
- **Symptom:** a chat with 30+ voice messages freezes or crashes the app;
  scrolling up through voice messages climbs to 6.4 GB and white-screens;
  clicking through 30-40 chats reaches 5 GB; Element X crashes after scrolling
  back two weeks; in 2016, scrolling up after joining ate gigabytes.
- **Root causes:** every voice-message tile in the loaded timeline
  downloaded and decoded the whole audio file to compute a waveform
  (`getPlaybackWaveform` near the heap limit, element-web#33647), each with its
  own worker that was never terminated (matrix-react-sdk#12442, fixed by
  sharing a single worker, #12520); loaded timeline events were never released
  while scrolling; image tiles decoded full-resolution images.
- **Triggers:** WhatsApp/Telegram-bridged rooms full of voice notes, long
  scrollback, switching between many rooms in one session.
- **Affected:** Element Web/Desktop 2016, 2023-2026; Element X iOS 2023.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/26239 (freezes or crashes with many voice messages; open since 2023)
  - https://github.com/element-hq/element-desktop/issues/2765 (2026: 6.4 GB then crash scrolling voice messages)
  - https://github.com/element-hq/element-web/issues/33647 (2026: hang on scroll; near heap limit in getPlaybackWaveform)
  - https://github.com/element-hq/element-desktop/issues/1268 (voice messages make typing sluggish, blank page)
  - https://github.com/element-hq/element-desktop/issues/1867 (room full of audio files crashes app)
  - https://github.com/matrix-org/matrix-react-sdk/pull/12442 (playback worker not terminated on destroy)
  - https://github.com/matrix-org/matrix-react-sdk/pull/12520 (reuse one playback worker)
  - https://github.com/element-hq/element-web/issues/27434 (tab reaches 5 GB after clicking 30-40 chats)
  - https://github.com/element-hq/element-x-ios/issues/2116 (crash after scrolling back a lot)
  - https://github.com/element-hq/element-web/issues/1691 (2016: hang consuming GBs after scrolling up)
- **Fabric invariant:** the timeline keeps a bounded window of materialised
  items (a few screens around the viewport); older chunks are dropped from
  memory and reloaded from the database. Media is fetched and decoded only
  for visible or near-visible rows, downsampled to display pixel size, through
  a shared pipeline with fixed concurrency. Voice waveforms come from event
  metadata (`org.matrix.msc1767.audio` waveform) or a cached small summary,
  never by decoding whole files per tile.
- **Regression test:** nio uploads 2,000 voice messages (60 s each) and
  2,000 photos (12 MP) into an encrypted room. Fabric scrolls from bottom to
  top and back (scripted). Assert peak RSS under a budget (e.g. 400 MB),
  bytes downloaded only for rows that were visible, and RSS back near
  baseline after returning to the bottom.

## MEM-03. Resource lifecycles without owners: listeners, handles, tasks and retain cycles leak over uptime

- **Severity / frequency:** major, chronic (2016-2026). **ARCHITECTURAL**
  (ownership and cancellation model).
- **Symptom:** RSS balloons to gigabytes over days; rooms get slower to open
  the longer the app runs ("hard restarting makes it fast again"); RAM and CPU
  grow each time a room is opened and closed; "MaxListenersExceeded" warnings;
  after logout the old client keeps syncing or issuing requests.
- **Root causes:**
  - Native room handles with timeline listeners never destroyed:
    `JoinedRustRoom.close()` did not call `destroy()`, so listeners
    accumulated and each room open slowed (element-x-android#4676, fixed by
    #4678; earlier #3179/#3186 added an LRU after the SDK removed its cache).
  - Retain cycles: `RoomProxy` and `RoomTimelineProvider` retaining each other
    (element-x-ios#216); an `Arc<ClientInner>` cycle through a background
    catch-up task leaking ~1 MB per client recreation (matrix-rust-sdk#6573);
    FFI objects needing manual destroy (matrix-rust-sdk#4156).
  - Per-tile listeners: every message tile subscribed to room membership for
    permission changes (element-web#10456); thread listeners re-added per
    sync (matrix-js-sdk#3463).
  - Background-task wrappers leaking (element-ios#5054); share-extension
    sessions strongly referenced from everywhere (element-ios#5871).
  - Logout not tearing down: a leaked client kept /syncing in 2016
    (element-web#629); ongoing requests after logout in 2025
    (matrix-rust-sdk#4723).
- **Affected:** all clients, 2016-2026.
- **Evidence:**
  - https://github.com/element-hq/element-x-android/issues/4676 (chats take seconds to open, slower over days)
  - https://github.com/element-hq/element-x-android/pull/4678 (fix: destroy JoinedRustRoom after use)
  - https://github.com/element-hq/element-x-android/issues/3179 (opening rooms excruciatingly slow until restart)
  - https://github.com/element-hq/element-x-android/issues/1245 (RAM and CPU grow opening/closing rooms)
  - https://github.com/element-hq/element-x-ios/issues/216 (RoomProxy retain cycle leaks every room)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/6573 (Arc cycle prevents Client drop)
  - https://github.com/element-hq/element-web/issues/10456 (listener per message tile)
  - https://github.com/element-hq/element-ios/issues/5054 (MXUIKitBackgroundTask leaks)
  - https://github.com/element-hq/element-android/issues/5217 (RSS balloons to GBs over days)
  - https://github.com/element-hq/element-web/issues/24725 (renderer RAM climbs by hundreds of MB per day)
  - https://github.com/element-hq/element-web/issues/2951 (2017: slow heap leak, hangs after 24 h)
  - https://github.com/element-hq/element-web/issues/629 (2016: leaked client keeps syncing after logout)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/4723 (requests continue after logout)
- **Fabric invariant:** every subscription, observation and background task
  has exactly one owner and is cancelled by the owner's deinit (structured
  concurrency: child tasks, `AsyncStream` termination handlers, no detached
  tasks without a registered owner). Views observe through weak references.
  Logout cancels the session's task tree and closes its database handles
  before returning. Opening and closing any screen is memory-neutral.
- **Regression test:** UI harness opens and closes a room 500 times, a
  thread 200 times and the quick switcher 200 times: a debug registry of live
  view models, timelines and observers returns to its baseline count; RSS
  drift below 5 MB. After logout, the proxy sees zero requests for 60 s and
  the store files are closed (no open file descriptors in `lsof` for the
  account directory).

## MEM-04. Notification process (extension or agent) leaks per event until killed, silently dropping notifications

- **Severity / frequency:** critical, recurrent (2020-2025).
  **ARCHITECTURAL** (process model and memory budget).
- **Symptom:** out of 10 messages only 2 produce notifications; the NSE
  shows generic "Message" text; share extension force-quits with a memory
  limit exception; SIGKILLs from holding a shared database lock while the app
  suspends.
- **Root cause:** the extension process is reused across pushes; each push
  leaked 6-9 MB (session objects not released) so after two or three pushes
  it exceeded the ~24 MB limit and was killed before posting
  (element-x-ios#1243, #1923, fixed by #2022 with SDK fixes; further reduced in
  #3992). Earlier, the legacy NSE OOMed loading the sync store
  (element-ios#3957) and logged its footprint to diagnose (#3887). Realm file
  locks held by the extension in the shared container caused RunningBoard
  SIGKILLs (matrix-ios-sdk#1452).
- **Fabric relevance:** Fabric's agent is long-lived (no per-push restart to
  hide leaks), must be light, and shares a store with the app under a
  cross-process lock. A per-event leak would grow forever; a lock held across
  suspension would block the app.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/1243 (6-9 MB leaked per push in NSE)
  - https://github.com/element-hq/element-x-ios/issues/1923 (missing notifications because of NSE memory leak)
  - https://github.com/element-hq/element-x-ios/pull/2022 (fix NSE leak)
  - https://github.com/element-hq/element-x-ios/pull/3992 (further decrease NSE memory consumption)
  - https://github.com/element-hq/element-ios/issues/3957 (OOM in sync response file store in NSE)
  - https://github.com/element-hq/element-ios/pull/3887 (log NSE memory footprint)
  - https://github.com/element-hq/element-ios/issues/2341 (share extension memory limit force-quit)
  - https://github.com/matrix-org/matrix-ios-sdk/issues/1452 (SIGKILL from Realm file locks app vs NSE)
- **Fabric invariant:** the agent's RSS is flat over time (slope ~0 per
  processed event) and below a fixed budget; it loads no UI frameworks it
  does not need; per-event allocations are released at the end of each batch
  (autorelease pools around batch processing); it holds the cross-process
  lock and database write transactions only for bounded intervals.
- **Regression test:** run only the agent against tuwunel; nio sends 10,000
  messages (half encrypted, mentions and keywords mixed) over an hour; sample
  agent RSS every 1,000 events: assert slope < 1 KB/event and absolute RSS
  < 40 MB; assert every notify-worthy event produced exactly one posted
  notification (protocol test double).

## MEM-05. Large files and bulk operations buffered whole in memory (upload, download, export, encryption)

- **Severity / frequency:** major, chronic (2017-2026). **ARCHITECTURAL**
  (media and export pipelines must stream).
- **Symptom:** a 20 MB video OOMs Element Android; a 134 MB MP4 crashes
  Element X Android with OutOfMemoryError then ANR; uploads over 2 GB fail
  instantly on Desktop; uploading 1.1 GB to an encrypted room freezes the
  computer; memory is not freed after uploading a video; chat export of
  16,479 events takes 29 minutes and 2.7 GB (89,000 events: 12 GB, crash).
- **Root cause:** whole files read into memory, encrypted in memory and sent
  as one buffer; request bodies buffered by the HTTP layer
  (matrix-rust-sdk#2106, still open); "stop loading media attachments into
  memory" open since 2023 (matrix-rust-sdk#1735); export building the entire
  HTML document and event list in memory.
- **Affected:** Element Web/Desktop 2017-2025, Element Android 2020, Element
  X Android 2025, Element iOS 2022, rust-sdk 2023-.
- **Evidence:**
  - https://github.com/element-hq/element-android/issues/1862 (20 MB video to encrypted room fails with OOM)
  - https://github.com/element-hq/element-x-android/issues/5256 (134 MB file: OutOfMemoryError, then ANR)
  - https://github.com/element-hq/element-web/issues/21091 (uploads > 2 GB fail instantly on Desktop)
  - https://github.com/element-hq/element-web/issues/32031 (2.1 GB upload freezes immediately)
  - https://github.com/element-hq/element-web/issues/5183 (2017: 1.1 GB encrypted upload freezes machine)
  - https://github.com/element-hq/element-web/issues/24237 (memory not freed after uploading video)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1735 (stop loading media attachments into memory)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2106 (stop buffering entire request body)
  - https://github.com/element-hq/element-ios/issues/6233 (crash uploading large files)
  - https://github.com/element-hq/element-web/issues/28785 (export: 29 minutes, 2.7 GB for 16k events)
  - https://github.com/element-hq/element-web/issues/21403 (export of 89k events uses 12 GB and crashes)
- **Fabric invariant:** attachments stream from file to network through
  AES-256-CTR and SHA-256 in fixed-size chunks (upload via `URLSession`
  upload task from a temporary encrypted file, download to a file with
  incremental decryption and hash verification before exposure). Memory use
  for any transfer or export is O(chunk), not O(file). Export writes
  incrementally to disk.
- **Regression test:** with tuwunel's media size limit raised, upload and
  download a 4 GB file to an encrypted room: peak RSS delta < 64 MB, hash
  verified, decrypted file equals source. Export a 100k-event room: RSS
  delta < 100 MB.

## MEM-06. Disk usage grows without bounds or eviction (caches, databases, WAL, logs)

- **Severity / frequency:** major, recurrent (2019-2026). **ARCHITECTURAL**
  (storage layout and budgets).
- **Symptom:** the app uses gigabytes of storage with no way to reclaim it;
  user data grows by hundreds of MB in minutes; a cache database reaches
  1 GB; SQLite WAL files grow to hundreds of MB and stay; the crypto Realm
  hits `mmap() failed` at 600 MB; logs fill the browser quota or the disk.
- **Root causes:** media and event caches with no budget or eviction
  (element-x-ios#2998); Realm append-only growth compacted only on cold
  launch with no open connections, which some builds never reached
  (element-android#5244, element-ios#3792); WAL not checkpointed/truncated
  (matrix-rust-sdk#6114); media stored in the same database as the event
  cache, inflating it and contending on locks (matrix-rust-sdk#5410); app
  shortcut bitmaps written unboundedly (element-android#7777); logs persisted
  without caps (element-call#906, element-web#22939).
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/2998 (cache grows unbounded, no way to flush)
  - https://github.com/element-hq/element-android/issues/2620 (>1 GB of user data within minutes)
  - https://github.com/element-hq/element-android/issues/5244 (database rarely compacted)
  - https://github.com/element-hq/element-android/issues/5078 (1 GB cache database should be discardable)
  - https://github.com/element-hq/element-ios/issues/3792 (Realm mmap failure; compact before OOM)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/6114 (WAL files not shrinking)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/5410 (create a separate store exclusively for media)
  - https://github.com/element-hq/element-android/issues/7777 (shortcut bitmaps fill device storage)
  - https://github.com/element-hq/element-call/issues/906 (logs exceed IndexedDB quota)
  - https://github.com/element-hq/element-web/issues/22939 (syslog filled to 50 GB)
- **Fabric invariant:** persistent state (account, crypto, sync position,
  unsent messages) is stored separately from caches (event cache, media,
  previews, search index). Every cache has a byte budget and LRU eviction;
  the WAL has `journal_size_limit` and periodic truncating checkpoints; the
  media cache is a directory of files indexed by the database, not blobs in
  the hot database. Storage use and "clear cache" are shown in settings and
  clearing caches never touches persistent state. Logs go only to unified
  logging (OS-managed retention).
- **Regression test:** ingest 5 GB of media and 1M events through tuwunel;
  assert cache size stays within budget after eviction, WAL size stays under
  the limit after a checkpoint, "clear cache" leaves the session, keys and
  outbox intact (log out/in not required; encrypted history still decrypts).

## MEM-07. Unbounded catch-up after sleep or downtime spikes memory and wedges the app

- **Severity / frequency:** major, recurrent (2016-2025). **ARCHITECTURAL**
  (batching of catch-up).
- **Symptom:** after opening the laptop the desktop app is a white screen or
  unresponsive for minutes; a huge incremental sync on Android never finishes
  processing, is cancelled when backgrounded, refetched and reprocessed in a
  loop (and to-device messages reprocessed, causing BAD_MAC); incremental
  sliding sync after days offline takes tens of seconds proportional to time
  away.
- **Root causes:** catch-up handled as one giant response processed in one
  go; overlapping persistence during dark-wake (MEM-01/PERF-01); processing
  not committed incrementally, so cancellation discarded all progress.
- **Evidence:**
  - https://github.com/element-hq/element-desktop/issues/680 (renderer OOMed during the night; white on wake)
  - https://github.com/matrix-org/matrix-js-sdk/pull/2392 (overlapping persists while asleep consume heap)
  - https://github.com/element-hq/element-web/issues/2647 (2016: heap so big after unsleeping that Chrome swaps)
  - https://github.com/element-hq/element-android/issues/5162 (huge sync never completes; reprocess loop; BAD_MAC)
  - https://github.com/element-hq/element-x-ios/issues/3223 (incremental sync O(time offline))
- **Fabric invariant:** catch-up is consumed in bounded batches (timeline
  limits, gappy sync with lazy back-fill), each committed atomically with the
  sync token it covers before the next is fetched; to-device messages are
  marked processed in the same transaction as their effects; cancellation
  (sleep, quit, lock handover) loses at most the uncommitted batch. Peak
  memory during catch-up is independent of downtime.
- **Regression test:** SIGSTOP the agent; nio sends 20,000 events across 200
  rooms plus 2,000 to-device key shares; SIGCONT. Assert peak RSS < budget,
  every to-device message applied exactly once (no Olm replay errors), and
  notifications limited per the catch-up policy. Repeat with SIGKILL midway:
  restart resumes from the last committed batch.

## MEM-08. Disk-full and quota exhaustion treated as fatal, silent, or destructive

- **Severity / frequency:** critical, recurrent (2016-2026). **ARCHITECTURAL**
  (write-failure policy).
- **Symptom:** encryption keys lost when the disk filled; sync silently
  stops; encrypted rooms show no timeline; "encryption disabled" displayed;
  the store is corrupted by an OOM during save; a failed token write later
  logs the user out and orphans the device.
- **Root causes:** browser storage evicted or closed under pressure
  (element-web#9108, #19392); write failures uncaught or swallowed
  (element-web#18423, #18895); fallback paths that read stale data
  (element-web#34866); non-atomic file writes (riot-android#540).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/4014 (desktop loses keys when disk is full)
  - https://github.com/element-hq/element-web/issues/6120 (fails in strange ways when IndexedDB is full)
  - https://github.com/element-hq/element-web/issues/6879 (e2e room has no timeline; IndexedDB full)
  - https://github.com/element-hq/element-web/issues/18895 (sync stops silently when out of disk space)
  - https://github.com/element-hq/element-web/issues/18423 (storage write failures are fatal)
  - https://github.com/element-hq/element-web/issues/19392 (encrypted store flushed at low disk space)
  - https://github.com/element-hq/element-web/issues/34866 (failed token write silently loses the session)
  - https://github.com/element-hq/riot-android/issues/540 (2016: OOM while saving corrupts the store)
- **Fabric invariant:** every write is transactional; `SQLITE_FULL`/
  `SQLITE_IOERR` abort the transaction without deleting or rewriting existing
  state; sync pauses with a visible "disk full" state and resumes when space
  is available; secrets and crypto state are never deleted because a write
  failed; tokens are rotated only after the new token is durably stored.
- **Regression test:** mount the account directory on a small disk image
  (`hdiutil create -size 64m`), fill it while nio sends messages: Fabric
  shows the error, keeps the old state readable, and after freeing space
  resumes from the last committed token with no lost or duplicated events and
  all keys present.

## MEM-09. Diagnostics and rare paths with unbounded allocations (logs, rageshakes, previews)

- **Severity / frequency:** minor to major, recurrent. Local.
- **Symptom:** rageshake OOMs Chrome; a single log line of 400 MB kills the
  app mid-call; a message preview template loop leaks memory and freezes the
  client; Chrome deadlocks for 40 s managing image caches.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/7433 (rageshake causes OOM)
  - https://github.com/element-hq/element-x-android/issues/7276 (400 MB allocation building one log line)
  - https://github.com/element-hq/element-web/issues/18314 (preview template infinite loop, memory leak and freeze)
  - https://github.com/element-hq/element-web/issues/12417 (Chrome locked ~40 s, image cache thrash)
- **Fabric invariant:** log export streams `OSLogStore` entries to a file
  without collecting them in memory; interpolated values are length-capped;
  string templating never re-scans substituted user content (see
  RENDER-02).
- **Regression test:** export logs after generating 1M debug entries: RSS
  delta < 50 MB; log a 100 MB string through the logging facade: stored
  entry truncated.

## MEM-10. Crypto bulk operations load every session at once (backup restore, export, reset, counts)

- **Severity / frequency:** major, recurrent (2020-2025). **ARCHITECTURAL**
  (crypto store APIs must be streaming and incremental).
- **Symptom:** restoring a key backup of ~100,000 keys took three hours;
  restoring a ~300 MB backup crashed Element iOS after five minutes; restoring
  a backup crash-looped Element Android; manual key export fails with an
  unknown database error on big accounts; resetting key backup blocks sending
  for minutes; counting room keys in the backup loop slows every send; key
  import from history sharing could not resume after a crash.
- **Root causes:** APIs that fetch, deserialise and often decrypt all inbound
  group sessions in one call (`get_inbound_group_sessions` for export and
  backup marking, matrix-rust-sdk#2914 and #2934), unindexed `count()` over the
  sessions store (element-web#26893), all-or-nothing backup download instead
  of per-session fetch on demand (matrix-rust-sdk#1267), no progress
  persistence for imports (matrix-rust-sdk#5112).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/19778 (backup restore of ~100k keys takes 3 hours)
  - https://github.com/element-hq/element-ios/issues/6156 (app crashes restoring a large online backup)
  - https://github.com/element-hq/element-android/issues/2262 (backing up keys makes the app crash repeatedly)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/2914 (export_room_keys fails on big database: all sessions in one go)
  - https://github.com/element-hq/element-web/issues/26681 (manual key export fails for big account)
  - https://github.com/element-hq/element-web/issues/26892 (resetting key backup blocks the whole application)
  - https://github.com/element-hq/element-web/issues/26893 (count() of room keys slow; degrades sends)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/2934 (fix: mark sessions backed up without loading all)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1267 (use backup per key instead of downloading all keys)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/5112 (restart key import after crash)
- **Fabric invariant:** every crypto-store operation over sessions is
  paginated or streamed with bounded memory; counts are maintained
  incrementally (or answered by an indexed query); backup upload, restore,
  import and export run as resumable background jobs with persisted cursors
  and progress, at lower priority than sends and decryption of visible
  events.
- **Regression test:** seed the crypto store with 200,000 inbound sessions
  (generated with vodozemac); run export, backup reset and full restore from
  a tuwunel key backup: RSS delta < 100 MB, sends in another room complete
  within 1 s during each job, and killing the process mid-restore resumes
  from the stored cursor.

## MEM-11. Native and decoded caches without byte accounting (image caches, storage engine caches, mmaps)

- **Severity / frequency:** major, recurrent (2016-2023). Local, with a
  budget rule.
- **Symptom:** Firefox grinds to a halt for 30 s in rooms with several 3 MB
  encrypted images; Chrome locks solid for ~40 s every hour managing an image
  cache; Element X iOS out-of-memory crashes traced to the Sled storage
  engine's cache; the Realm crypto store fails with `mmap() failed: Cannot
  allocate memory` at 600 MB.
- **Root causes:** decoded bitmaps cached at full resolution without size
  accounting; storage-engine page caches left at defaults sized for servers;
  memory-mapped database files growing with uncompacted data.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/2678 (2016: Firefox halts on rooms with large encrypted images)
  - https://github.com/element-hq/element-web/issues/12417 (Chrome locked ~40 s; image cache thrash)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1471 (OOM crashes in Element X; reduce Sled cache)
  - https://github.com/element-hq/element-ios/issues/3792 (Realm mmap failure at 600 MB)
  - https://github.com/element-hq/element-x-ios/issues/531 (Element X out-of-memory crashes)
- **Fabric invariant:** decoded image caches are `NSCache`/LRU structures
  costed by decoded byte size with a global cap (scaled to physical memory)
  and purged on memory-pressure notifications (`DispatchSource` memory
  pressure); SQLite `cache_size` and `mmap_size` are set explicitly per
  connection with small values for the agent; nothing caches full-resolution
  decoded images for timeline display.
- **Regression test:** open a room with 500 12 MP images and scroll: decoded
  cache stays under its cap; simulate a memory-pressure warning: caches drop
  and RSS falls; agent connections report the configured `cache_size`.

---

## Cross-references

- Snapshot persistence (sync accumulator) cost and freezes: PERF-01.
- Startup memory and migration spikes: STARTUP-02 and STARTUP-08.
- Media pipeline correctness (dimensions, retries, auth): MEDIA-01..04.
