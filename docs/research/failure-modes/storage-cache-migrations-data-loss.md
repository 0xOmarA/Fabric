# Failure modes: storage, caches, migrations, data loss

Research for Fabric (native macOS Matrix client using SQLite3, with an app and a
background agent sharing one store). Every link was validated against the
harvested corpus.

## Overview

The digest matched 2187 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| synapse | 600 | matrix-authentication-service | 86 |
| element-web | 393 | element-x-android | 83 |
| matrix-rust-sdk | 298 | matrix-ios-sdk | 61 |
| element-android | 233 | element-x-ios | 45 |
| matrix-js-sdk | 98 | sliding-sync | 38 |
| element-ios | 88 | others | 164 |

By year: 2015=4, 2016=16, 2017=90, 2018=55, 2019=88, 2020=146, 2021=167,
2022=178, 2023=341, 2024=398, 2025=415, 2026=289.

Synapse dominates the raw count with server-side database operations (state
groups, portdb, background updates). Those matter to Fabric only where they
surface as client-visible breakage (a broken room with no create event:
[synapse#18606](https://github.com/element-hq/synapse/issues/18606)). The client-side history has three eras.

**2015-2019: browser storage and Riot.**

- localStorage and IndexedDB quotas: [element-web#3660](https://github.com/element-hq/element-web/issues/3660) "we can run out of
  localstorage", [element-web#6120](https://github.com/element-hq/element-web/issues/6120).
- The whole sync accumulator stored as one IndexedDB value hit the 128 MB limit
  ([element-web#7147](https://github.com/element-hq/element-web/issues/7147)).
- Gaps from `limited` syncs ([element-web#3375](https://github.com/element-hq/element-web/issues/3375)).
- Two tabs corrupting lazy-loading state ([element-web#7432](https://github.com/element-hq/element-web/issues/7432)).
- iOS `MXFileStore` archives and Android Realm migrations crashing at launch
  ([element-android#3335](https://github.com/element-hq/element-android/issues/3335), [element-android#5243](https://github.com/element-hq/element-android/issues/5243)).

**2020-2023: crypto store integrity, NSE multi-process stores, Realm growth.**

- "App performance progressively degrades over the week"
  ([element-android#6617](https://github.com/element-hq/element-android/issues/6617)).
- The NSE failed to persist Megolm sessions ([element-ios#5426](https://github.com/element-hq/element-ios/issues/5426)).

**2023-2026: the Rust-crypto migration on web and the rust-sdk SQLite stores.**

- Migrations taking 5 minutes with no feedback ([element-web#26865](https://github.com/element-hq/element-web/issues/26865)).
- "Unable to restore session" from half-initialised legacy stores
  ([element-web#27447](https://github.com/element-hq/element-web/issues/27447)).
- A lost pickle key ([element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816)).
- "database is locked" ([matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362)).
- WAL growth ([matrix-rust-sdk#6004](https://github.com/matrix-org/matrix-rust-sdk/pull/6004)).
- Three years of cross-process lock work ([matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313) through
  [matrix-rust-sdk#6674](https://github.com/matrix-org/matrix-rust-sdk/pull/6674)).

The universal user remedy across all of it is "clear cache and reload": 229
issues mention clearing the cache, in every year from 2016 to 2026 and in every
client repo. Element Web even has a `Z-Cache-Confusion` label (22 issues).

The architectural lesson: the local store must be a transactional, normalized,
self-validating replica with per-room repair. It must never be a write-behind
blob cache whose only recovery is a wipe.

---

## S1. Sync persistence is not atomic: the token advances without the data

- **Severity:** critical (lost room keys leading to permanent UTDs, lost or partial
  room state, gaps), occasional but chronic. **ARCHITECTURAL** (persistence
  ordering).
- **Symptom:**
  - "If you restart (e.g. upgrade) Element while it's waiting to process a
    m.room_key, it'll drop it and you'll get UISIs" ([element-web#23113](https://github.com/element-hq/element-web/issues/23113)).
  - Rooms persisted with partial state after a bad initial sync, permanently
    ([element-web#16749](https://github.com/element-hq/element-web/issues/16749), [matrix-js-sdk#2817](https://github.com/matrix-org/matrix-js-sdk/issues/2817)).
  - A DM whose state lacked `m.room.encryption` because sync processing fell over,
    so messages went out unencrypted ([element-web#19705](https://github.com/element-hq/element-web/issues/19705)).
  - Hydrogen's sync transaction was aborted by the browser during machine suspend,
    "bricking sync" ([hydrogen-web#180](https://github.com/element-hq/hydrogen-web/issues/180)), with an `AbortError` after a
    `ConstraintError` on the previous sync ([hydrogen-web#340](https://github.com/element-hq/hydrogen-web/issues/340)).
  - An "incompatible cache" warning after sleeping mid-sync
    ([element-web#7905](https://github.com/element-hq/element-web/issues/7905)).
  - DM status lost after an OOM crash ([riot-android#1398](https://github.com/element-hq/riot-android/issues/1398), 2017).
  - The NSE failed to persist Megolm sessions, causing an "explosion of UISIs"
    ([element-ios#5426](https://github.com/element-hq/element-ios/issues/5426)).
- **Root cause:** "The sync token is persisted before all `to_device`s have been
  processed, so the next time the app launches it will use the saved token, thus
  ack'ing the previous `to_device` chunk" ([element-meta#762](https://github.com/element-hq/element-meta/issues/762), Z-Chronic,
  2022-2024). Room state, timeline, crypto state and the token lived in different
  stores (IndexedDB sync accumulator, crypto store, localStorage) written at
  different times.
- **Triggers:** app quit, crash or update during processing, OS suspend
  aborting transactions, a background process (NSE or agent) killed by the OS,
  disk full mid-write, and an exception half-way through a response.
- **Affected:** riot-android 2017, element-web 2017-2024, element-ios 2022,
  hydrogen 2020-2021, all platforms per [element-meta#762](https://github.com/element-hq/element-meta/issues/762).
- **Fix history:** patched per platform by ordering, not by atomicity. Android
  saves the token only after all to-device messages are processed. iOS
  effectively replays cached syncs from the NSE. The meta issue was closed in
  2024 after the web side moved to Rust crypto, which the maintainers confirmed
  in the closing comments on [element-meta#762](https://github.com/element-hq/element-meta/issues/762).
- **Invariant:**
  - Processing one sync response is one SQLite write transaction containing:
    - all state changes
    - timeline chunks and gap records
    - account data and receipts
    - Olm/Megolm state changes from to-device processing
    - room key imports
    - the new `next_batch`
  - The token advances if and only if the transaction commits.
  - Re-processing the same response after a crash is idempotent (keyed by event
    IDs and to-device message IDs).
  - Decryption of timeline events may be deferred, but key material is never
    acknowledged before it is durable.
- **Regression test:** fault injection with a hook that SIGKILLs Fabric (app or
  agent) at N random points inside sync processing, 200 iterations.
  1. Per iteration, nio sends an encrypted message with a new Megolm session to
     Fabric.
  2. After each restart, assert every message is decryptable, the room state hash
     equals tuwunel's `/state`, and no event is missing or duplicated in the
     timeline.

## S2. Monolithic cache blobs: one value per account or room, size limits, slow startup

- **Severity:** critical (stops persisting syncs, unable to restore session),
  frequent on large accounts. **ARCHITECTURAL** (schema).
- **Symptom:**
  - Riot "stopped storing syncs": `The serialized value is too large
    (size=135103244 bytes, max=133169152 bytes)` ([element-web#7147](https://github.com/element-hq/element-web/issues/7147)).
  - "Unable to restore session (Failed to read large IndexedDB value)"
    ([element-web#27870](https://github.com/element-hq/element-web/issues/27870), [element-web#32893](https://github.com/element-hq/element-web/issues/32893), 2024-2026).
  - Firefox deadlocks loading sync data ([element-web#17891](https://github.com/element-hq/element-web/issues/17891)).
  - IndexedDB performance regression in normal operation ([element-web#3252](https://github.com/element-hq/element-web/issues/3252),
    2017).
  - The first `MXFileStore` commit "can take tens of seconds" and later commits
    queue behind it ([matrix-ios-sdk#272](https://github.com/matrix-org/matrix-ios-sdk/issues/272)). Events were stored via
    `NSKeyedArchiver` encodings ([matrix-ios-sdk#315](https://github.com/matrix-org/matrix-ios-sdk/issues/315)).
  - Racing archivers crashed in `saveReceipts` ([matrix-ios-sdk#1810](https://github.com/matrix-org/matrix-ios-sdk/issues/1810),
    [matrix-ios-sdk#1904](https://github.com/matrix-org/matrix-ios-sdk/pull/1904), still open in 2025).
  - The client was very slow to restore the session after a crypto migration
    ([element-web#26948](https://github.com/element-hq/element-web/issues/26948)).
- **Root cause:** the js-sdk `SyncAccumulator` serialised the whole accumulated
  sync (all rooms' state and recent timeline) as one object, re-written
  periodically. iOS archived whole dictionaries per commit. Size and write
  amplification grew with the account.
- **Invariant:**
  - A normalized relational schema (rooms, state entries, events, timeline chunks,
    gaps, receipts, account data, members), with writes proportional to the delta.
  - No single row larger than about 1 MB (large event content is spilled or
    rejected).
  - Startup reads only what the first screen needs (room summaries).
  - All reads and writes are SQL with indexes. There is no global in-memory copy
    of the store.
- **Regression test:** generate an account with 2000 rooms and 200k events (scripted
  nio sends into tuwunel). Assert:
  - Fabric's cold start to the room list is under 300 ms.
  - Processing an incremental sync with 100 events writes under 2 MB.
  - No SQLite row is over 1 MB.
  - The DB file grows roughly linearly with event count.

## S3. Write failures (disk full, quota, I/O errors) are silent or misinterpreted

- **Severity:** critical (silent stop of sync, encryption misreported, keys lost).
  **ARCHITECTURAL** (error propagation from the store).
- **Symptom:**
  - "Sync stops running when you run out of disk space, silently"
    ([element-web#18895](https://github.com/element-hq/element-web/issues/18895)).
  - "localStorage / IndexDB write failures are fatal", causing undefined behaviour
    up to "irretrievable data loss" ([element-web#18423](https://github.com/element-hq/element-web/issues/18423)).
  - A full IndexedDB caused syncs not to be saved and "Encryption being reported
    as disabled in rooms" ([element-web#6120](https://github.com/element-hq/element-web/issues/6120)).
  - An e2e room had no timeline ([element-web#6879](https://github.com/element-hq/element-web/issues/6879)).
  - "Desktop client loses keys when disk is full" ([element-web#4014](https://github.com/element-hq/element-web/issues/4014), 2017).
  - Modernizr claimed no localStorage when it was full ([element-web#3897](https://github.com/element-hq/element-web/issues/3897)).
  - A full localStorage broke the app ([element-web#18258](https://github.com/element-hq/element-web/issues/18258)).
  - Element Call unusable when the quota was exceeded ([element-call#906](https://github.com/element-hq/element-call/issues/906)).
  - "Missing session data" after the disk was full ([element-web#25463](https://github.com/element-hq/element-web/issues/25463)).
  - The recovery key was removed while low on space ([element-web#34200](https://github.com/element-hq/element-web/issues/34200)).
  - A failed token write silently doomed the session ([element-web#34866](https://github.com/element-hq/element-web/issues/34866)).
- **Root cause:**
  - Writes were fire-and-forget or caught and logged.
  - Reads after a failed write returned "absent", which code treated as a
    legitimate state (no encryption, no session).
- **Invariant:**
  - Every store write returns a typed result. Failure aborts the enclosing
    transaction, stops advancing sync, and sets a global `StorageHealth.degraded`
    state with a visible banner ("Disk full: Fabric has paused syncing").
  - Absence is represented only by explicit rows, never inferred from a failed
    read.
  - Before large operations (initial sync, backup restore) Fabric checks free
    space (`volumeAvailableCapacityForImportantUsage`).
- **Regression test:** run Fabric with its store on a size-limited disk image (a
  64 MB APFS image via `hdiutil`). Fill it during sync. Assert:
  - sync pauses with the degraded state
  - no `NotEncrypted` state appears for encrypted rooms
  - the session and keys remain readable
  - freeing space resumes from the last committed token with no data loss

## S4. Schema migrations: slow with no feedback, block launch, half-applied, can't downgrade

- **Severity:** critical (app won't start; offered wipe), occasional per release.
  **ARCHITECTURAL** (migration framework).
- **Symptom:**
  - A crypto store migration "takes 5 minutes and doesn't warn you"
    ([element-web#26865](https://github.com/element-hq/element-web/issues/26865)).
  - The session is slow to restore after migration ([element-web#26948](https://github.com/element-hq/element-web/issues/26948)).
  - "Migration to rust failed with Unable to load session"
    ([element-web#27423](https://github.com/element-hq/element-web/issues/27423)).
  - A "half-initialised legacy indexeddb crypto store" made Rust crypto think it
    must migrate empty data, then fail ([element-web#27447](https://github.com/element-hq/element-web/issues/27447), fixed by
    [matrix-js-sdk#4218](https://github.com/matrix-org/matrix-js-sdk/pull/4218)).
  - An upgrade to a new wasm build broke session restore: "invalid type: boolean
    false, expected u8". It was rolled back ([element-web#26837](https://github.com/element-hq/element-web/issues/26837)).
  - Realm crashes at launch with `RealmMigrationNeededException`
    ([element-android#3335](https://github.com/element-hq/element-android/issues/3335), [element-android#5243](https://github.com/element-hq/element-android/issues/5243),
    [element-android#9040](https://github.com/element-hq/element-android/issues/9040) still in 2025).
  - Migrations ran in `Application.onCreate` and caused ANRs. They were moved to
    background with UI ([element-android#6548](https://github.com/element-hq/element-android/pull/6548)).
  - An infinite loop at startup migrating from Riot ([element-android#1699](https://github.com/element-hq/element-android/issues/1699)).
  - The migration dropped notification settings ([element-android#1723](https://github.com/element-hq/element-android/issues/1723)).
  - Rooms vanished after a nightly upgrade ([element-web#21130](https://github.com/element-hq/element-web/issues/21130)).
  - "Unable to load session after Riot update" ([element-web#6647](https://github.com/element-hq/element-web/issues/6647), 2018).
  - Fails to start after a Chrome downgrade ([element-web#27520](https://github.com/element-hq/element-web/issues/27520)).
  - "A newer version had already run", so the client offers to delete encrypted
    messages ([element-web#31607](https://github.com/element-hq/element-web/issues/31607)).
  - Unable to restore after an OS reinstall with the old profile
    ([element-web#31998](https://github.com/element-hq/element-web/issues/31998)).
- **Root cause:**
  - Migrations were not transactional or idempotent.
  - They ran on the launch thread and weren't tested from real old store
    snapshots.
  - Version-skew handling was "refuse and offer wipe".
- **Invariant:**
  - Numbered migrations, each one SQLite transaction (`user_version` updated in
    the same transaction), idempotent, run off the main thread with a progress UI
    if expected to take more than 1 s.
  - CI opens a fixture DB from every previously released schema version and
    migrates it.
  - A DB with a newer `user_version` opens read-only with a "please update" state.
    It is never wiped.
  - A migration failure leaves the previous version intact (copy-on-migrate for
    non-trivial changes).
- **Regression test:**
  1. A fixture DB per released schema, starting at schema 1. Migrate each.
     Assert data equivalence and migration time under 1 s for 100k events.
  2. Kill mid-migration and relaunch: it completes and data is intact.
  3. Open with `user_version` = current + 1: read-only mode, no writes, no
     deletion.

## S5. No self-healing: "clear cache and reload" is the universal fix

- **Severity:** critical (systemic). **ARCHITECTURAL** (replica validation and
  per-room repair).
- **Symptom:**
  - "Missing room name, fixed by clear cache" ([element-web#8246](https://github.com/element-hq/element-web/issues/8246), open since
    2019).
  - "Potential client/server state mismatch bugs ... not being recovered from
    gracefully" ([element-web#7843](https://github.com/element-hq/element-web/issues/7843)).
  - "Upgrading a room is an easy way to desync state from the server", with some
    users having to clear the cache multiple times ([element-web#8136](https://github.com/element-hq/element-web/issues/8136)).
  - DMs vanished from the list and search ([element-web#21592](https://github.com/element-hq/element-web/issues/21592)).
  - Long-left rooms keep reappearing ([element-web#17907](https://github.com/element-hq/element-web/issues/17907)).
  - Matrix HQ missing until clear cache ([element-x-ios#1359](https://github.com/element-hq/element-x-ios/issues/1359)).
  - Element iOS repeatedly "loses my rooms" ([element-ios#5924](https://github.com/element-hq/element-ios/issues/5924), fixed by
    recreating missing summaries in [matrix-ios-sdk#1475](https://github.com/matrix-org/matrix-ios-sdk/pull/1475) and by not clearing
    the file store when the stream token is missing in [matrix-ios-sdk#1485](https://github.com/matrix-org/matrix-ios-sdk/pull/1485)).
  - A duplicate DM that can't be removed: "Please add clear cache & reload soon"
    ([matrix-rust-sdk#2773](https://github.com/matrix-org/matrix-rust-sdk/issues/2773)).
  - Clearing the cache itself zeroed membership counts
    ([element-android#7849](https://github.com/element-hq/element-android/issues/7849)) or lost avatars ([element-web#7705](https://github.com/element-hq/element-web/issues/7705),
    [element-web#8017](https://github.com/element-hq/element-web/issues/8017)).
  - A user clears the cache weekly ([element-android#1216](https://github.com/element-hq/element-android/issues/1216)).
  - "Clear cache and reload should probably explain what it actually does"
    ([element-web#5800](https://github.com/element-hq/element-web/issues/5800), 2017).
  - Back-pagination mutated live state through a shared mutable object
    (`membersCount` copied by reference), so live room state was corrupted
    ([matrix-ios-sdk#906](https://github.com/matrix-org/matrix-ios-sdk/pull/906)).
- **Root cause:**
  - The local store is a write-behind copy that is never re-validated against the
    server.
  - Incremental sync only delivers deltas, so a wrong local value stays wrong
    forever.
  - There was no per-room repair, so the only tool was a global wipe and initial
    sync, which loses local-only data (pending messages, some keys in older
    designs).
- **Invariant:**
  - Detectable inconsistencies trigger an automatic per-room resync: re-fetch
    `/state` and the latest timeline chunk, then atomically replace room state and
    insert a gap.
  - Detectable inconsistencies include:
    - missing `m.room.create`
    - summary member counts disagreeing with stored members
    - an encrypted room whose encryption state is unknown
    - a name computed from heroes while the server summary says a name exists
    - a room ID appearing twice
  - A manual "Repair this room" action exists.
  - No feature requires wiping the whole store.
  - In-memory models are immutable snapshots, so pagination can't mutate live
    state.
- **Regression test:**
  1. Corrupt the store deliberately (delete `m.room.name` and the encryption rows
     for room R, and set the member count to 0). Launch.
  2. Assert Fabric detects it and resyncs R within one sync cycle, with the
     correct name and encryption and no user action. Other rooms are untouched.
  3. Back-paginate 500 events in R and assert the live state hash is unchanged.

## S6. Multiple processes or tabs sharing one store: stale caches, expired leases, "database is locked", one process clearing another's data

- **Severity:** critical (Olm/Megolm corruption, duplicated OTK uploads, lost
  rooms), occasional. **ARCHITECTURAL** (process model and concurrency control).
  Directly relevant to Fabric's app-plus-agent design.
- **Symptom:**
  - "Olm is prone to race conditions across multiple tabs"
    ([element-web#2325](https://github.com/element-hq/element-web/issues/2325), 2016).
  - Lazy-loading settings state corrupted with two tabs ([element-web#7432](https://github.com/element-hq/element-web/issues/7432)).
  - Element Web locked out multiple tabs entirely ([element-web#25157](https://github.com/element-hq/element-web/issues/25157)), which
    then broke multi-tab users ([element-web#26231](https://github.com/element-hq/element-web/issues/26231)).
  - "Canonical multiple processes causes badness bug" ([element-web#32209](https://github.com/element-hq/element-web/issues/32209)).
  - An "Element is running in a different tab" warning after upgrading Desktop
    ([element-desktop#1246](https://github.com/element-hq/element-desktop/issues/1246)).
  - Windows storage locked or corrupted after an update
    ([element-web#32336](https://github.com/element-hq/element-web/issues/32336)).
  - iOS: the NSE could encrypt events, reusing keys ([element-ios#7751](https://github.com/element-hq/element-ios/issues/7751)).
  - iOS: the background store cleared the main file store
    ([matrix-ios-sdk#1485](https://github.com/matrix-org/matrix-ios-sdk/pull/1485)).
  - rust-sdk: the cross-process lock "doesn't seem to work", with the app and NSE
    both doing encryption syncs, which caused "OneTime key already exists" and
    UTDs ([matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313), 2024-2026).
  - rust-sdk: thousands of `database is locked` errors, causing "desynchronization
    of the in-memory representation of a timeline and the on-disk persisted
    representation ... (best case: duplication of or missing events; worst case:
    panics)" ([matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362)).
  - rust-sdk: a crypto-store lock change made duplicate OTK uploads worse and was
    reverted ([matrix-rust-sdk#6482](https://github.com/matrix-org/matrix-rust-sdk/issues/6482)).
  - rust-sdk: dropping a lock released it while a guard was still alive
    ([matrix-rust-sdk#6674](https://github.com/matrix-org/matrix-rust-sdk/pull/6674)).
  - rust-sdk: mandatory locks were made optional again for battery reasons
    ([matrix-rust-sdk#6105](https://github.com/matrix-org/matrix-rust-sdk/issues/6105), [element-x-android#6231](https://github.com/element-hq/element-x-android/pull/6231)).
- **Root cause:**
  - **Stale caches.** Each process kept in-memory caches (OlmMachine, event cache,
    state) that went stale when another process wrote. The "dirty lock" concept
    came only in 2025 ([matrix-rust-sdk#4874](https://github.com/matrix-org/matrix-rust-sdk/issues/4874)).
  - **Lease expiry while suspended.** [matrix-rust-sdk#6404](https://github.com/matrix-org/matrix-rust-sdk/issues/6404) describes the
    exact failure for a lease-based lock: "process A acquires the lock; process A
    is suspended; lock's lease expires; process B acquires the lock ... modifies
    the OlmMachine ... process A is resumed; process A keeps modifying the
    OlmMachine without having refreshed it!"
  - **Unsafe state store.** A cross-process lock on the state store "wouldn't be
    safe (because we don't have any way to reload all the caches for the state
    store)" ([matrix-rust-sdk#2472](https://github.com/matrix-org/matrix-rust-sdk/issues/2472)).
- **Triggers:** an app and extension or agent running together, laptop sleep
  (suspends a process holding a lease), long GC or debugger pauses, SQLite
  read-to-write transaction upgrades, and multiple windows or tabs.
- **Invariant:**
  - **Single writer.** One process at a time holds the writer role through a
    fenced lease. A monotonically increasing `ownerGeneration` is stored in the DB
    itself, and every write transaction begins with `BEGIN IMMEDIATE` and verifies
    `ownerGeneration == mine` inside the transaction, aborting otherwise. That
    makes a suspended former owner's writes impossible.
  - **Cache invalidation.** Acquiring or re-acquiring ownership with a changed
    generation invalidates all in-memory caches (crypto machine, summaries, event
    cache).
  - **Readers.** Non-owners open read-only connections and never mutate.
  - **SQLite settings.** WAL mode, `busy_timeout`, and write transactions always
    `BEGIN IMMEDIATE`, so there are no read-to-write upgrades.
  - **Destructive cleanup.** Only the owner may perform it, and never as a
    reaction to missing data.
- **Regression test:**
  1. Run Fabric app and agent concurrently for 30 minutes of nio traffic
     (encrypted messages, to-device keys).
  2. Every 20 s randomly SIGSTOP the current owner for longer than the lease,
     then SIGCONT.
  3. Assert:
     - no write from a stale-generation process is committed (DB audit log)
     - no OTK is uploaded twice (proxy log)
     - every message decrypts
     - zero `SQLITE_BUSY` errors surface as failures

## S7. Unbounded growth: database, WAL and media cache grow to gigabytes; performance degrades over time

- **Severity:** major (performance and disk), frequent for long-lived installs.
  **ARCHITECTURAL** (retention and compaction policy).
- **Symptom:**
  - "App cache grows unbounded, with no way to flush it", gigabytes
    ([element-x-ios#2998](https://github.com/element-hq/element-x-ios/issues/2998)).
  - "App performance progressively degrades over the week after clearing cache",
    with 15-45 s interactions ([element-android#6617](https://github.com/element-hq/element-android/issues/6617), S-Critical).
  - The data grows to several GB every 2-3 months until the app clears itself
    ([element-android#8048](https://github.com/element-hq/element-android/issues/8048)).
  - F-Droid builds never compacted Realm because a keep-alive service prevented a
    cold start ([element-android#5244](https://github.com/element-hq/element-android/issues/5244)).
  - Periodic cleanup was requested in 2019 ([element-android#392](https://github.com/element-hq/element-android/issues/392)).
  - Realm had to be compacted before OOM ([matrix-ios-sdk#939](https://github.com/matrix-org/matrix-ios-sdk/pull/939)).
  - rust-sdk WAL files grew and didn't shrink, so manual checkpoints were added
    ([matrix-rust-sdk#6004](https://github.com/matrix-org/matrix-rust-sdk/pull/6004)).
  - VACUUM was added after a media move and after removing a room
    ([matrix-rust-sdk#4602](https://github.com/matrix-org/matrix-rust-sdk/pull/4602), [matrix-rust-sdk#4651](https://github.com/matrix-org/matrix-rust-sdk/pull/4651)).
  - Element X Android added vacuuming ([element-x-android#5858](https://github.com/element-hq/element-x-android/pull/5858)), and computing
    DB sizes caused ANRs ([element-x-android#7017](https://github.com/element-hq/element-x-android/pull/7017)).
  - Every commit fsyncs (WAL plus `synchronous=FULL`) ([matrix-rust-sdk#6797](https://github.com/matrix-org/matrix-rust-sdk/issues/6797)).
  - The proxy DB grew ([sliding-sync#372](https://github.com/matrix-org/sliding-sync/issues/372)).
- **Root cause:**
  - Caches were append-only, with no eviction of old timeline chunks or media.
  - Compaction was tied to app lifecycle events that never happen for always-on
    processes (relevant to Fabric's agent).
  - Long-running read transactions prevented WAL checkpoints.
- **Invariant:**
  - Explicit storage budgets per class:
    - Room state and crypto: permanent.
    - Timeline: the most recent N chunks per room plus anything pinned, with older
      chunks evicted and re-paginated on demand.
    - Media cache: size-capped LRU.
  - Periodic `wal_checkpoint(TRUNCATE)` and incremental vacuum run on a timer in
    whichever process owns the store, not only at launch.
  - `synchronous` is chosen per database: FULL for the crypto store, NORMAL for
    caches.
  - Storage metrics are shown in settings.
  - Day-365 performance equals day-1 performance within 10% for the same visible
    workload.
- **Regression test:** a simulated year of activity (scripted nio traffic: 2M events
  across 500 rooms, 5 GB of media) with the agent running continuously. Assert the
  DB plus WAL stays under budget, the media cache is under its cap, the WAL is
  checkpointed (under 64 MB), and room-open latency is unchanged versus a fresh
  store.

## S8. Store encryption keys lost or inaccessible, making the whole store unreadable

- **Severity:** critical, occasional. **ARCHITECTURAL** (key custody). See also
  the auth report A3.
- **Symptom:**
  - The pickle key that encrypts the access token and "the entire crypto DB" is
    forgotten by the system keyring ([element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816),
    [element-web#32521](https://github.com/element-hq/element-web/issues/32521)).
  - The keyring backend changed, so it "cannot migrate" ([element-desktop#2822](https://github.com/element-hq/element-desktop/issues/2822)).
  - Keys are unusable while the keyring is locked, even after unlocking
    ([element-web#32279](https://github.com/element-hq/element-web/issues/32279)).
  - The DB key file was accessed before creation, crashing at launch
    ([element-x-android#2846](https://github.com/element-hq/element-x-android/issues/2846)).
- **Invariant:**
  - The DB key lives in the macOS data-protection keychain, in an access group
    shared by the app and agent.
  - A key-check value (an HMAC of a constant) is stored in the DB header row, so
    "wrong or missing key" is detected distinctly from corruption.
  - Unavailability waits and retries. Absence triggers the "re-login, keep the
    device" flow (not a wipe).
  - Creation of the key and the DB is ordered: key first, confirmed, then the DB.
- **Regression test:** keychain behind a protocol. Return
  `errSecInteractionNotAllowed` for 30 s at launch: Fabric waits and opens the DB.
  Return `errSecItemNotFound` with an existing DB: Fabric shows a specific
  recovery path and leaves the DB file untouched.

## S9. Recovery UX that wipes data on error

- **Severity:** critical (irreversible loss of history and keys), occasional.
  **ARCHITECTURAL** (recovery policy). See also the auth report A4.
- **Symptom:**
  - An "Unable to restore session" modal that, when dismissed by a background
    click, destroyed the session ([element-web#35272](https://github.com/element-hq/element-web/issues/35272), P1, Sep 2026).
  - On a newer-version marker, the client offered to delete all encrypted messages
    ([element-web#31607](https://github.com/element-hq/element-web/issues/31607)).
  - "Error page even after clearing cache" ([element-web#24245](https://github.com/element-hq/element-web/issues/24245)).
  - Clearing the cache plus "remove recent messages" crashed the client
    ([element-web#15903](https://github.com/element-hq/element-web/issues/15903)).
  - The iOS background store cleared the file store when the token was missing
    ([matrix-ios-sdk#1485](https://github.com/matrix-org/matrix-ios-sdk/pull/1485)).
  - Android auto-clears caches every 2-3 months ([element-android#8048](https://github.com/element-hq/element-android/issues/8048)).
- **Invariant:**
  - Error screens offer non-destructive options first: retry, open read-only,
    export keys, send logs.
  - Destructive actions require typed confirmation, are never the default button,
    and never fire on dismissal.
  - Before any wipe, Fabric exports room keys to a file or confirms the backup is
    complete.
- **Regression test:** UI test across all startup error states (DB newer, DB
  corrupt, key missing, migration failure): dismissing or closing the dialog never
  modifies the store directory (checksum before and after).

## S10. In-process concurrency: in-memory and on-disk divergence, racing writers, lock poisoning

- **Severity:** major, occasional. **ARCHITECTURAL** (concurrency model).
- **Symptom:**
  - Racing `saveReceipts` commits crashed in `NSKeyedArchiver`
    ([matrix-ios-sdk#1810](https://github.com/matrix-org/matrix-ios-sdk/issues/1810), fix PR still open: [matrix-ios-sdk#1904](https://github.com/matrix-org/matrix-ios-sdk/pull/1904)).
  - Timeline in-memory vs on-disk desync, causing duplicates or panics
    ([matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362)).
  - Event-cache lock poisoning semantics ([matrix-rust-sdk#4285](https://github.com/matrix-org/matrix-rust-sdk/pull/4285)), and "locks
    that panic when poisoned" ([matrix-rust-sdk#4486](https://github.com/matrix-org/matrix-rust-sdk/pull/4486)).
  - IndexedDB operations needing to defer awaiting until commit
    ([matrix-rust-sdk#6892](https://github.com/matrix-org/matrix-rust-sdk/pull/6892)).
  - Back-state sharing a mutable object with live state
    ([matrix-ios-sdk#906](https://github.com/matrix-org/matrix-ios-sdk/pull/906)).
  - Hydrogen `ConstraintError` then `AbortError` on the members store
    ([hydrogen-web#340](https://github.com/element-hq/hydrogen-web/issues/340)).
- **Invariant:**
  - Each database has one serial writer (a Swift actor) that owns all write
    transactions.
  - In-memory models are immutable values published after commit, never mutated
    ahead of it.
  - Swift 6 strict concurrency (Sendable) is enforced. There is no shared mutable
    reference state across tasks.
- **Regression test:** a stress test with 50 concurrent tasks issuing reads and
  writes (receipts, timeline inserts, state updates) for 10 minutes under Thread
  Sanitizer. Zero races, zero crashes, and the final state equals a serial replay
  of the same operations.

## S11. Derived indexes (search index, summaries, space graph) corrupt or inconsistent and not rebuildable

- **Severity:** major, frequent on Desktop (search). **ARCHITECTURAL** (canonical
  vs derived data).
- **Symptom:**
  - "Message search initialisation failed" ([element-desktop#904](https://github.com/element-hq/element-desktop/issues/904), 45 comments).
  - A Seshat DB error disables search ([element-web#14229](https://github.com/element-hq/element-web/issues/14229)).
  - "db locked" and "corrupt db" errors ([element-web#12791](https://github.com/element-hq/element-web/issues/12791),
    [element-web#33376](https://github.com/element-hq/element-web/issues/33376)).
  - An invalid passphrase ([element-web#20836](https://github.com/element-hq/element-web/issues/20836)), or the index failing to
    initialise ([element-web#21158](https://github.com/element-hq/element-web/issues/21158)).
  - The UI searches with a broken index ([element-web#32056](https://github.com/element-hq/element-web/issues/32056)).
  - An indexer panic and I/O errors in 2026 ([element-web#33501](https://github.com/element-hq/element-web/issues/33501),
    [element-web#35198](https://github.com/element-hq/element-web/issues/35198)).
  - Room summaries missing, needing recreation ([matrix-ios-sdk#1475](https://github.com/matrix-org/matrix-ios-sdk/pull/1475)).
- **Invariant:**
  - Canonical tables (events, state, keys) are the only source of truth.
  - Every derived structure (FTS index, room summaries, space graph, unread
    counters) records the canonical version it was built from, and can be
    verified and rebuilt incrementally in the background without user action.
  - A corrupt derived index degrades only its feature.
- **Regression test:** truncate the FTS table and delete 10% of summaries. Fabric
  detects it on launch, rebuilds both in the background, search works within 60 s
  for 100k events, and the room list stays usable throughout.
