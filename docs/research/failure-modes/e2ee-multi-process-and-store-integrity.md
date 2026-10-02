# Failure modes: multi-process access and crypto store integrity

Scope: everything that corrupts, forks, loses, rolls back or locks up the
local crypto and session store: multiple processes or tabs, cross-process
locks, cache invalidation, durability, credential and store-key storage (OS
keychains), schema migrations, SQLite contention, deserialisation, OS backups
and device transfer, and the background process (iOS NSE, which is the closest
analogue to Fabric's background agent). Fabric's requirements already demand
"exactly one process owns sync and the crypto store at any moment ... through a
cross-process lock with leases"; this file shows how that exact design failed
in Element and what it must look like instead. Related files:
`e2ee-unable-to-decrypt.md` (symptoms of these failures),
`security-privacy.md` (secret purging).

## Overview

Digest match count: 282 complaint items (narrow patterns; many related items
are filed under UTD and storage domains).

| Repo | Items | Repo | Items |
|---|---|---|---|
| matrix-rust-sdk | 98 | element-desktop | 8 |
| element-web | 60 | synapse | 8 |
| element-ios | 22 | matrix-react-sdk | 6 |
| matrix-js-sdk | 22 | element-call | 5 |
| matrix-ios-sdk | 14 | hydrogen-web, riot-android | 4 each |
| element-android | 10 | element-meta, element-x-android, element-x-ios | 3 each |
| vodozemac | 9 | matrix-authentication-service | 2 |
| sliding-sync | 1 | | |

By year: 2015=1, 2016=6, 2017=10, 2018=6, 2019=13, 2020=16, 2021=22, 2022=27,
2023=48, 2024=58, 2025=32, 2026=43.

What dominates: matrix-rust-sdk, because Element X on iOS runs the main app and
the notification service extension (NSE) as separate processes sharing one
SQLite store, and the SDK had to build a cross-process lock, a "dirty" flag,
cache reloads and store-level locks one bug at a time (2023-2026). Element Web
and Desktop contribute two clusters: multiple tabs (2016-2023) and lost or
unreadable pickle keys in the OS keychain (2020-2026).

How it evolved:

- 2016-2018: multiple browser tabs fight over localStorage Olm state
  ([element-web#2325](https://github.com/element-hq/element-web/issues/2325)); restoring a device from backup breaks Olm
  ([element-web#3822](https://github.com/element-hq/element-web/issues/3822)); keys excluded from Google backup after a public report
  ([riot-android#949](https://github.com/element-hq/riot-android/issues/949)); localStorage runs out ([element-web#3660](https://github.com/element-hq/element-web/issues/3660)).
- 2019-2022: Element iOS NSE and share extension race the main app
  ([element-ios#5426](https://github.com/element-hq/element-ios/issues/5426), [element-ios#4104](https://github.com/element-hq/element-ios/issues/4104)); Realm store disappears on full disk
  ([element-ios#2361](https://github.com/element-hq/element-ios/issues/2361)); IndexedDB eviction ([element-web#12410](https://github.com/element-hq/element-web/issues/12410)); pickle keys
  move into the OS keychain via keytar ([element-desktop#95](https://github.com/element-hq/element-desktop/pull/95)) and start getting
  lost ([element-web#16343](https://github.com/element-hq/element-web/issues/16343)).
- 2023-2024: Element X multi-process: wedged sessions from stale caches
  ([matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110)), a lock that "doesn't seem to work"
  ([matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313)), Element iOS removes its share extension
  ([element-ios#7618](https://github.com/element-hq/element-ios/issues/7618)); Element Web's migration to Rust crypto produces a wave of
  "Unable to restore session" errors ([element-web#27423](https://github.com/element-hq/element-web/issues/27423), [element-web#27447](https://github.com/element-hq/element-web/issues/27447)).
- 2025-2026: SQLite "database is locked" at scale ([matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362)),
  lease locks extended to the event cache and media store, the lock-drop bug
  ([matrix-rust-sdk#6674](https://github.com/matrix-org/matrix-rust-sdk/pull/6674)), "crypto must refresh its state when the lock is
  dirty" ([matrix-rust-sdk#6404](https://github.com/matrix-org/matrix-rust-sdk/issues/6404)), keychain-unreadable data loss
  ([element-web#33986](https://github.com/element-hq/element-web/pull/33986)), non-atomic logout ([element-web#35064](https://github.com/element-hq/element-web/issues/35064)).

Recurring themes: a store designed for one process later shared by several;
leases and in-memory caches instead of database-native exclusion; multi-entity
effects not committed together; secrets and credentials living in a different
place, with a different lifetime, from the store they protect; tri-state
conditions (unreadable, unknown) collapsed into "absent".

Failure modes, ordered by severity times frequency:

1. Several processes mutate crypto state concurrently
2. Lease-based cross-process locks fail under suspension and drop
3. In-memory caches go stale after another process writes
4. Ratchet state and sync position are not persisted atomically and durably
5. Credentials survive while the crypto store is lost, so the device gets new identity keys
6. The store-encryption key in the OS keychain is lost, locked or overwritten
7. Schema migrations corrupt or brick the store
8. Two sync consumers or two app instances run for one device
9. A restored, copied or transferred store rolls back Olm state
10. SQLite BUSY errors and lock contention desynchronise state or freeze the app
11. The app keeps running with a broken crypto store, or treats transient errors as permanent
12. One undecodable stored value corrupts or stalls everything
13. Effects produced by the background process are invisible to the app
14. The background process leaks memory or misses its budget

---

## 1. Several processes mutate crypto state concurrently

Severity: critical. Frequency: recurring across every multi-process design
(2016-2024). ARCHITECTURAL (process model).

**Symptom.** UTDs for messages sent right after using the share extension;
explosions of UTDs after the NSE handled pushes; wedged Olm sessions; duplicate
Olm ratchet keys in the wild; one-time keys forgotten.

**Root cause.** Each process (tab, NSE, share extension, Siri intent) loaded
crypto objects, mutated them and wrote them back with no exclusion:

- 2016: two tabs generated different one-time keys and only one set was
  persisted; a tab creating outbound sessions overwrote an inbound session the
  other tab had just saved ([element-web#2325](https://github.com/element-hq/element-web/issues/2325)).
- Element iOS: the NSE stored a Megolm session that the main app then could not
  find ([element-ios#5426](https://github.com/element-hq/element-ios/issues/5426), [element-ios#5445](https://github.com/element-hq/element-ios/issues/5445)); the share extension reused
  Megolm indices ([element-ios#7499](https://github.com/element-hq/element-ios/issues/7499)); the NSE encrypted replies to key
  requests ([element-ios#7751](https://github.com/element-hq/element-ios/issues/7751)); Element gave up and removed the share
  extension, notification reply and Siri ([element-ios#7618](https://github.com/element-hq/element-ios/issues/7618)).
- A server-side analysis found 118 duplicate Olm ciphertexts with the same
  ratchet key and chain index, from Element iOS, Cinny and Element Desktop;
  the working theory was unsafe read-modify-write of session pickles across
  processes ([element-meta#2302](https://github.com/element-hq/element-meta/issues/2302)).
- Element Call broke "if you have two browser tabs open" ([element-call#170](https://github.com/element-hq/element-call/issues/170)).

**Affected.** Element Web 2016-2023, Element iOS 2021-2024, Element X iOS
2023-2026, Cinny.

**Fix history and recurrence.** Locks bolted on per store (crypto, then event
cache, then media), with integration tests for the NSE race
([matrix-rust-sdk#3343](https://github.com/matrix-org/matrix-rust-sdk/pull/3343)); features removed on Element iOS. Recurred with each
new process.

**Evidence.** [element-web#2325](https://github.com/element-hq/element-web/issues/2325), [element-ios#5426](https://github.com/element-hq/element-ios/issues/5426), [element-ios#5445](https://github.com/element-hq/element-ios/issues/5445),
[element-ios#7499](https://github.com/element-hq/element-ios/issues/7499), [element-ios#7751](https://github.com/element-hq/element-ios/issues/7751), [element-ios#7618](https://github.com/element-hq/element-ios/issues/7618),
[element-meta#2302](https://github.com/element-hq/element-meta/issues/2302), [element-call#170](https://github.com/element-hq/element-call/issues/170), [matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110),
[matrix-rust-sdk#3343](https://github.com/matrix-org/matrix-rust-sdk/pull/3343).

**Design invariant (Fabric).**
1. One role, one holder: exactly one process holds the crypto-owner role. Only
   the owner encrypts, decrypts Olm, changes one-time keys, device tracking,
   outbound sessions or the sync position.
2. Every crypto mutation is a read-modify-write inside a single SQLite write
   transaction taken by the owner; nothing is mutated from a copy read in an
   earlier transaction.
3. Non-owners (the app while the agent owns, a notification action, a CLI)
   only read committed data and submit work through a durable request queue
   that the owner drains.

**Regression test.** Fault injection (concurrency stress): run the app, the
agent and a test harness process on one store; for 10 minutes, all three try
to send, decrypt and rotate keys while ownership is handed over every few
seconds; assert nio decrypts every message, no two events share a Megolm
`(session, index)`, no two Olm messages share `(ratchet key, chain index)`, and
an audit table of writer generations never shows a write from a non-owner.

---

## 2. Lease-based cross-process locks fail under suspension and drop

Severity: critical. Frequency: hard to observe, catastrophic when hit (2024-2026).
ARCHITECTURAL (locking primitive).

**Symptom.** Despite a cross-process lock, the main app and the NSE both make
an encryption sync request at the same time, with overlapping `pos` and
`since` values; flaky lease tests; a lock released while a guard is still in
use.

**Root cause.** The Rust SDK's `CrossProcessLock` is a lease row in the
database renewed by a background task, with a "generation" to detect that
another process wrote ("dirty"):

- Rageshakes showed the app's and the NSE's sync requests overlapping, so the
  lock did not provide exclusion ([matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313), open two years).
- A suspended holder resumes after its lease expired and another process took
  and modified the state, then keeps writing without refreshing
  ([matrix-rust-sdk#6404](https://github.com/matrix-org/matrix-rust-sdk/issues/6404): "process A acquires the lock, process A is
  suspended, lock's lease expires, process B acquires ... process A keeps
  modifying the OlmMachine without having refreshed it").
- Dropping the lock object released the lock even while guards were alive
  ([matrix-rust-sdk#6674](https://github.com/matrix-org/matrix-rust-sdk/pull/6674)).
- The crypto layer kept its own lease value and dirtiness check alongside the
  generic lock ([matrix-rust-sdk#6269](https://github.com/matrix-org/matrix-rust-sdk/issues/6269)).
- The lock did not cover the whole request-to-response flow of a sync, so
  sharing a position across processes was disabled as racy
  ([matrix-rust-sdk#2525](https://github.com/matrix-org/matrix-rust-sdk/pull/2525)).
- Lease tests were flaky ([matrix-rust-sdk#5751](https://github.com/matrix-org/matrix-rust-sdk/issues/5751), [matrix-rust-sdk#6899](https://github.com/matrix-org/matrix-rust-sdk/pull/6899)); the
  lease writes cost battery on platforms that do not need them
  ([matrix-rust-sdk#6105](https://github.com/matrix-org/matrix-rust-sdk/issues/6105)).

**Triggers.** iOS suspending processes; on macOS: App Nap, sleep/wake,
`SIGSTOP`, a debugger, heavy load; clock jumps.

**Affected.** matrix-rust-sdk (Element X iOS) 2023-2026.

**Evidence.** [matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313), [matrix-rust-sdk#6404](https://github.com/matrix-org/matrix-rust-sdk/issues/6404),
[matrix-rust-sdk#6674](https://github.com/matrix-org/matrix-rust-sdk/pull/6674), [matrix-rust-sdk#6269](https://github.com/matrix-org/matrix-rust-sdk/issues/6269), [matrix-rust-sdk#2525](https://github.com/matrix-org/matrix-rust-sdk/pull/2525),
[matrix-rust-sdk#5751](https://github.com/matrix-org/matrix-rust-sdk/issues/5751), [matrix-rust-sdk#6899](https://github.com/matrix-org/matrix-rust-sdk/pull/6899), [matrix-rust-sdk#6105](https://github.com/matrix-org/matrix-rust-sdk/issues/6105).

**Design invariant (Fabric).**
1. Ownership is never inferred from wall-clock leases. It is held with an
   OS-level lock on a lock file (`flock`/`fcntl`), which the kernel releases
   only when the holder releases it or dies; a suspended holder keeps it.
2. Ownership changes only by voluntary release (handover request answered) or
   by holder death. A live but unresponsive holder is never displaced by
   timeout; a watchdog may terminate it, which then releases the lock.
3. A monotonically increasing owner generation (fencing token) is stored in
   the database; every owner write transaction compares it and aborts on
   mismatch, so even a logic bug cannot let a stale owner write.
4. The lock scope covers request construction, the network call and the
   commit of the response for every sync and every crypto operation.

**Regression test.** Fault injection (signals): the owner process is sent
`SIGSTOP` for 2 minutes while the other process requests ownership; assert the
requester does not obtain ownership and no write occurs; `SIGCONT`; the owner
completes its transaction normally. `SIGKILL` the owner; assert the other
process acquires ownership within 1 s, bumps the generation, and any write
attempted with the old generation (simulated) is rejected. Clock jump of plus
and minus 2 hours during the test changes nothing.

---

## 3. In-memory caches go stale after another process writes

Severity: critical. Frequency: occasional (2023-2026). ARCHITECTURAL.

**Symptom.** Olm sessions wedge when control switches between the main app and
the NSE; "OneTime key already exists" loops; keys received by the
notification process never trigger redecryption in the app.

**Root cause.** Each process kept its own cache of the Olm account, sessions
and one-time keys; when the other process advanced them, the cache was not
invalidated: Element X ([matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110), fixed by clearing the session
cache on regeneration, [matrix-rust-sdk#3338](https://github.com/matrix-org/matrix-rust-sdk/pull/3338)); Element iOS
([element-ios#7790](https://github.com/element-hq/element-ios/issues/7790), fixed on foreground in [matrix-ios-sdk#1854](https://github.com/matrix-org/matrix-ios-sdk/pull/1854));
"already exists" loops resolved by force-reloading the account
([matrix-rust-sdk#6206](https://github.com/matrix-org/matrix-rust-sdk/pull/6206)); the state store could not be shared safely because
its caches could not be reloaded ([matrix-rust-sdk#2472](https://github.com/matrix-org/matrix-rust-sdk/issues/2472)).

**Evidence.** [matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110), [matrix-rust-sdk#3338](https://github.com/matrix-org/matrix-rust-sdk/pull/3338),
[element-ios#7790](https://github.com/element-hq/element-ios/issues/7790), [matrix-ios-sdk#1854](https://github.com/matrix-org/matrix-ios-sdk/pull/1854), [matrix-rust-sdk#6206](https://github.com/matrix-org/matrix-rust-sdk/pull/6206),
[matrix-rust-sdk#2472](https://github.com/matrix-org/matrix-rust-sdk/issues/2472), [matrix-rust-sdk#5856](https://github.com/matrix-org/matrix-rust-sdk/pull/5856), [matrix-rust-sdk#4445](https://github.com/matrix-org/matrix-rust-sdk/issues/4445).

**Design invariant (Fabric).**
1. Caches of persisted state are keyed by the database change counter (SQLite
   `PRAGMA data_version` or a generation row); at the start of every
   transaction the process compares the counter and drops caches if anything
   else wrote.
2. Crypto secrets (account, sessions) are not cached across transactions at
   all; they are read inside the transaction that uses them.

**Regression test.** The agent owns sync and receives a new Olm session from
nio; ownership moves to the app; nio sends the next Olm message on that
session; assert the app decrypts it without error and without reloading by
restart. Repeat 100 times with random handover timing.

---

## 4. Ratchet state and sync position are not persisted atomically and durably

Severity: critical. Frequency: chronic. ARCHITECTURAL (transaction boundaries).

**Symptom.** Lost to-device messages after a restart, wedged Olm sessions after
a crash or power cut, forgotten one-time keys, a backup reset that is not
resumed after a refresh, and a logout that leaves storage half-wiped so the
next launch fails with "no pickle key found".

**Root cause.** Effects that belong together were committed separately or not
durably: sync token before to-device processing ([element-meta#762](https://github.com/element-hq/element-meta/issues/762)); Olm
session writes lost ([matrix-rust-sdk#3975](https://github.com/matrix-org/matrix-rust-sdk/issues/3975)) or not durable because IndexedDB
uses relaxed durability ([matrix-rust-sdk#3354](https://github.com/matrix-org/matrix-rust-sdk/issues/3354), [element-meta#2302](https://github.com/element-hq/element-meta/issues/2302));
one-time keys uploaded and then forgotten ([matrix-rust-sdk#1415](https://github.com/matrix-org/matrix-rust-sdk/issues/1415)); backup
reset as one huge non-resumable transaction ([element-web#26892](https://github.com/element-hq/element-web/issues/26892)); logout
destroys the pickle key, then waits on the network, then clears storage, and
users close the app in between ([element-web#35064](https://github.com/element-hq/element-web/issues/35064)). Many transactions per
sync were also a performance problem ([element-android#7879](https://github.com/element-hq/element-android/pull/7879)).

**Evidence.** [element-meta#762](https://github.com/element-hq/element-meta/issues/762), [matrix-rust-sdk#3975](https://github.com/matrix-org/matrix-rust-sdk/issues/3975),
[matrix-rust-sdk#3354](https://github.com/matrix-org/matrix-rust-sdk/issues/3354), [element-meta#2302](https://github.com/element-hq/element-meta/issues/2302), [matrix-rust-sdk#1415](https://github.com/matrix-org/matrix-rust-sdk/issues/1415),
[element-web#26892](https://github.com/element-hq/element-web/issues/26892), [element-web#35064](https://github.com/element-hq/element-web/issues/35064), [element-android#7879](https://github.com/element-hq/element-android/pull/7879).

**Design invariant (Fabric).**
1. The crypto database runs in WAL mode with `synchronous=FULL`; a sync
   response's crypto effects and the new sync position commit in one
   transaction.
2. Encrypting a to-device or room message and enqueuing the ciphertext in the
   outbox happen in one transaction; nothing leaves the process before commit.
3. Multi-step destructive operations (logout, reset) are journaled: a marker
   row is written first, each step is idempotent, and launch resumes an
   unfinished journal before doing anything else.

**Regression test.** Fault injection (crash loop): run 1,000 iterations of
"receive a random batch from nio, send a random message, kill -9 at a random
instant", restarting each time; after every restart check invariants (stored
to-device position matches applied effects, Olm sessions agree with nio, no
orphan outbox entries) and finally that every message decrypts on both sides.
Logout variant: kill at each logout step; assert the next launch completes the
wipe and shows the login screen.

---

## 5. Credentials survive while the crypto store is lost, so the device gets new identity keys

Severity: critical. Frequency: recurring 2017-2024. ARCHITECTURAL (lifetime
coupling).

**Symptom.** After an update, a full disk, or the OS clearing caches, the app
still logs in as the same device ID but uploads new Ed25519 and Curve25519
keys; everyone else sees a changed device key, refuses to talk to it, or shows
UTDs; previously decrypted history is gone.

**Root cause.** The access token and device ID were stored separately (keychain,
localStorage, preferences) from the crypto store (IndexedDB, Realm, SQLite in
`Library/Caches`). When the store vanished, the SDK created a fresh Olm account
for the old device ID: Element X kept its databases in `Library/Caches`, which
iOS purges when low on space ([element-x-ios#389](https://github.com/element-hq/element-x-ios/issues/389)); Element iOS's Realm store
disappeared on a full disk and was recreated with new keys
([element-ios#2361](https://github.com/element-hq/element-ios/issues/2361)); browsers evicted IndexedDB while localStorage remained
([element-web#12410](https://github.com/element-hq/element-web/issues/12410)); every Riot Desktop update changed the device key
([element-web#6808](https://github.com/element-hq/element-web/issues/6808), 2018); RiotX rotated keys for the current device
([element-android#1170](https://github.com/element-hq/element-android/issues/1170)); riot-android and Element iOS reports of a new key
with an unchanged device ID ([riot-android#1274](https://github.com/element-hq/riot-android/issues/1274), [element-ios#1217](https://github.com/element-hq/element-ios/issues/1217)); Synapse
keeps stale signatures when a device ID is reused ([synapse#17376](https://github.com/element-hq/synapse/issues/17376)). The
opposite also happened: a leftover store for an old session blocked the next
login ([matrix-rust-sdk#3270](https://github.com/matrix-org/matrix-rust-sdk/issues/3270)).

**Evidence.** [element-x-ios#389](https://github.com/element-hq/element-x-ios/issues/389), [element-ios#2361](https://github.com/element-hq/element-ios/issues/2361), [element-web#12410](https://github.com/element-hq/element-web/issues/12410),
[element-web#6808](https://github.com/element-hq/element-web/issues/6808), [element-android#1170](https://github.com/element-hq/element-android/issues/1170), [riot-android#1274](https://github.com/element-hq/riot-android/issues/1274),
[element-ios#1217](https://github.com/element-hq/element-ios/issues/1217), [element-web#23714](https://github.com/element-hq/element-web/issues/23714), [element-web#3660](https://github.com/element-hq/element-web/issues/3660),
[synapse#17376](https://github.com/element-hq/synapse/issues/17376), [matrix-rust-sdk#3270](https://github.com/matrix-org/matrix-rust-sdk/issues/3270).

**Design invariant (Fabric).**
1. Credentials and the crypto store are one unit: the access and refresh
   tokens and the device ID are stored inside the account's store (sealed), and
   the store records the `(user ID, device ID)` it belongs to.
2. If the store is missing or unreadable while other traces of a session exist,
   Fabric never creates a new Olm account for that device ID: it discards the
   session (best-effort logout of that device) and logs in as a new device.
3. The store lives in `~/Library/Application Support/<bundle id>/`, never in
   `Caches` or temporary directories.
4. Logout deletes the store; login refuses to reuse a store bound to another
   device.

**Regression test.** Delete the account's database while keeping everything
else, then launch: assert no `/keys/upload` with new identity keys for the old
device ID, the user is asked to log in, the new login has a different device
ID, and nio sees the old device removed. Leftover-store variant: log out with a
test hook that skips deletion, log in again; assert Fabric discards the stale
store rather than failing.

---

## 6. The store-encryption key in the OS keychain is lost, locked or overwritten

Severity: critical (permanent session and history loss). Frequency: occasional
to frequent on desktop (2020-2026). ARCHITECTURAL; directly relevant to Fabric,
which keeps one Keychain item per account under ad-hoc code signing.

**Symptom.** "Unable to restore session" with "Error decrypting secret
access_token: bad MAC" or "no pickle key found"; a boot loop; the app refuses to
start ("unsupported keyring"); the app cannot use keys after the keyring is
unlocked; Desktop and Nightly overwrite each other's keys; profiles share one
key.

**Root cause.** Element Desktop encrypts the access token and crypto store with
a pickle key kept in the OS keychain (keytar, later Electron `safeStorage`):

- The key was lost for unknown reasons ([element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), 28 comments;
  [element-web#32521](https://github.com/element-hq/element-web/issues/32521), [element-web#34096](https://github.com/element-hq/element-web/issues/34096), [element-desktop#2232](https://github.com/element-hq/element-desktop/issues/2232)).
- A wrong key produced "bad MAC" and a boot loop ([element-web#16343](https://github.com/element-hq/element-web/issues/16343),
  [element-desktop#1077](https://github.com/element-hq/element-desktop/issues/1077)).
- A locked keyring was read as "absent"; the app fell back to a default key and
  then overwrote the still-valid stored secret, turning a transient keychain
  hiccup (locked keychain, ACL invalidated by an app re-sign or update) into
  permanent loss ([element-web#33986](https://github.com/element-hq/element-web/pull/33986), 2026).
- The app did not retry after the keyring was unlocked ([element-web#32279](https://github.com/element-hq/element-web/issues/32279)).
- Release channels and profiles were not namespaced ([element-web#15432](https://github.com/element-hq/element-web/issues/15432),
  [element-web#14287](https://github.com/element-hq/element-web/issues/14287)).
- No usable keyring meant the app would not start without "weaker encryption"
  ([element-desktop#2420](https://github.com/element-hq/element-desktop/issues/2420)).
- Half-finished logout destroyed the key first ([element-web#35064](https://github.com/element-hq/element-web/issues/35064)).

**Evidence.** [element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), [element-web#32521](https://github.com/element-hq/element-web/issues/32521),
[element-desktop#1077](https://github.com/element-hq/element-desktop/issues/1077), [element-web#16343](https://github.com/element-hq/element-web/issues/16343), [element-web#33986](https://github.com/element-hq/element-web/pull/33986),
[element-web#32279](https://github.com/element-hq/element-web/issues/32279), [element-web#15432](https://github.com/element-hq/element-web/issues/15432), [element-web#14287](https://github.com/element-hq/element-web/issues/14287),
[element-desktop#2420](https://github.com/element-hq/element-desktop/issues/2420), [element-web#34096](https://github.com/element-hq/element-web/issues/34096), [element-web#27544](https://github.com/element-hq/element-web/issues/27544),
[element-web#32262](https://github.com/element-hq/element-web/issues/32262).

**Design invariant (Fabric).**
1. Keychain reads return a three-way result: `present(key)`, `absent`,
   `unavailable(OSStatus)`. Only a confirmed `absent` combined with an absent
   store counts as "no session".
2. `unavailable` (locked keychain, user interaction not allowed, ACL mismatch
   after a rebuild) never causes overwriting, deleting or re-creating the
   item, or wiping the store: Fabric shows a locked state, retries on unlock
   notifications and on user action, and both app and agent behave the same.
3. Keychain items are namespaced by account and by build channel (and the
   agent uses the same item via the same rules).
4. Items are created with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
   (not synchronisable) and deleted only by explicit logout.

**Regression test.** Unit and integration with the `SecretStore` protocol
mocked to return `unavailable` at launch: assert Fabric shows the locked state,
writes nothing to the Keychain and does not touch the store; switch the mock to
`present`; assert the session resumes without data loss. Manual (documented)
check: rebuild with a new ad-hoc signature and confirm the access prompt path
leads to resumption, not a new session.

---

## 7. Schema migrations corrupt or brick the store

Severity: critical. Frequency: wave-like at each major upgrade (2018, 2024,
2026). ARCHITECTURAL (migration discipline).

**Symptom.** "Unable to restore session" after an upgrade; a five-minute silent
migration that users kill halfway; a migration that finishes migrating 80,000
sessions then hangs and leaves the database unopenable; decryption failing
after an upgrade with "invalid type: byte array, expected a base64 string";
decryption errors after a downgrade; a migration failing on SQLite builds with
double-quoted string literals disabled.

**Root cause.** Migrations triggered by heuristics (an empty, half-initialised
legacy store looked like one needing migration, [element-web#27447](https://github.com/element-hq/element-web/issues/27447)); old
libolm pickle formats unsupported ([element-web#27449](https://github.com/element-hq/element-web/issues/27449)); serialisation changes
that broke existing rows ([element-web#26837](https://github.com/element-hq/element-web/issues/26837) rolled back,
[matrix-rust-sdk#4500](https://github.com/matrix-org/matrix-rust-sdk/pull/4500)); long migrations with no progress
([element-web#26865](https://github.com/element-hq/element-web/issues/26865), [element-web#26948](https://github.com/element-hq/element-web/issues/26948)); downgrades opening newer data
([element-web#29774](https://github.com/element-hq/element-web/issues/29774)); SQL relying on non-standard quoting
([matrix-rust-sdk#6647](https://github.com/matrix-org/matrix-rust-sdk/issues/6647)); off-by-one in libolm key-counter import
([vodozemac#382](https://github.com/matrix-org/vodozemac/issues/382), fixed [vodozemac#383](https://github.com/matrix-org/vodozemac/pull/383)); keys left behind in the legacy store
([element-android#8814](https://github.com/element-hq/element-android/issues/8814)); unexpected migrations on Element iOS
([element-ios#4594](https://github.com/element-hq/element-ios/issues/4594)).

**Evidence.** [element-web#27423](https://github.com/element-hq/element-web/issues/27423), [element-web#27447](https://github.com/element-hq/element-web/issues/27447), [element-web#27449](https://github.com/element-hq/element-web/issues/27449),
[element-web#26837](https://github.com/element-hq/element-web/issues/26837), [matrix-rust-sdk#4500](https://github.com/matrix-org/matrix-rust-sdk/pull/4500), [element-web#26865](https://github.com/element-hq/element-web/issues/26865),
[element-web#26948](https://github.com/element-hq/element-web/issues/26948), [element-web#29774](https://github.com/element-hq/element-web/issues/29774), [matrix-rust-sdk#6647](https://github.com/matrix-org/matrix-rust-sdk/issues/6647),
[vodozemac#382](https://github.com/matrix-org/vodozemac/issues/382), [element-android#8814](https://github.com/element-hq/element-android/issues/8814), [element-ios#4594](https://github.com/element-hq/element-ios/issues/4594),
[element-web#6647](https://github.com/element-hq/element-web/issues/6647).

**Design invariant (Fabric).**
1. The schema version is an explicit integer; migrations are numbered,
   transactional, idempotent and run only from a known version (never from a
   heuristic), with an explicit "initialised" marker.
2. A binary refuses to open a store whose schema is newer than it supports and
   says so; it never writes to it.
3. Fixtures of every released schema version are checked into the repository,
   and every migration path is tested from each fixture.
4. Migration SQL uses only standard quoting and is tested against the macOS
   system SQLite's compile options (Fabric links the system `SQLite3`).
5. Migrations that may exceed a second show progress and are resumable.

**Regression test.** Open each historical fixture with the current build:
assert successful migration and that sampled content (sessions, events) is
intact and decryptable. Open a fixture marked with a future schema: assert
refusal and that the file hash is unchanged. Run migrations under
`PRAGMA` settings equivalent to `SQLITE_DQS=0` (or a debug build compiled that
way) in CI.

---

## 8. Two sync consumers or two app instances run for one device

Severity: critical. Frequency: occasional (2016-2024). ARCHITECTURAL.

**Symptom.** Element Call participants disappear; verification and E2EE
misbehave with a background tab open; after a Windows update, the old version's
process keeps the store locked and the new version thinks the session is lost;
Desktop and Nightly fight over keys.

**Root cause.** Two loops consumed the same to-device stream and acknowledged
messages for each other ([element-web#21039](https://github.com/element-hq/element-web/issues/21039)); a stray sliding-sync proxy
poller did the same ([element-web#27426](https://github.com/element-hq/element-web/issues/27426)); after an update the parent process
of the old version lingered with the database locked ([element-web#32336](https://github.com/element-hq/element-web/issues/32336));
two channels of the app shared state ([element-web#15432](https://github.com/element-hq/element-web/issues/15432)); a single-tab lock
was finally added in 2023 ([element-web#26182](https://github.com/element-hq/element-web/issues/26182)).

**Evidence.** [element-web#21039](https://github.com/element-hq/element-web/issues/21039), [element-web#27426](https://github.com/element-hq/element-web/issues/27426), [element-web#32336](https://github.com/element-hq/element-web/issues/32336),
[element-web#15432](https://github.com/element-hq/element-web/issues/15432), [element-web#26182](https://github.com/element-hq/element-web/issues/26182), [element-call#170](https://github.com/element-hq/element-call/issues/170),
[element-android#2312](https://github.com/element-hq/element-android/issues/2312), [element-web#8917](https://github.com/element-hq/element-web/issues/8917).

**Design invariant (Fabric).**
1. The owner lock from mode 2 also guarantees a single sync loop per account
   device, including across two copies of `Fabric.app` on disk, debug and
   release builds, and app plus agent.
2. A second app instance attaches as a non-owner client (or activates the
   first instance and exits).
3. An app update stops the agent from the old bundle and starts the new one;
   the owner lock records the build version, and a process never writes to a
   store migrated by a newer build (mode 7).

**Regression test.** Launch two copies of the app bundle from different paths
plus the agent; nio sends 100 to-device messages; assert exactly one process
syncs (proxy log shows one long-poll per device) and all 100 are applied
exactly once.

---

## 9. A restored, copied or transferred store rolls back Olm state

Severity: critical. Frequency: rare per user, but easy to trigger on macOS with
Time Machine or Migration Assistant. ARCHITECTURAL.

**Symptom.** After restoring a phone or browser from backup, or moving to a new
phone with device-to-device transfer, Olm is broken with peers and the app
keeps asking to verify; with iCloud or Google backup enabled, keys and message
contents are copied to a cloud backup.

**Root cause.** The Double Ratchet cannot survive rollback: a restored snapshot
reuses ratchet keys and one-time keys that the other side already consumed
([element-web#3822](https://github.com/element-hq/element-web/issues/3822), 2017). Platform backups copied the stores: Riot Android
had to block Google backup of keys ([riot-android#949](https://github.com/element-hq/riot-android/issues/949)); Element iOS backed up
58 MB including keys and media to iCloud until everything was excluded
([element-ios#5498](https://github.com/element-hq/element-ios/issues/5498), [matrix-ios-sdk#1361](https://github.com/matrix-org/matrix-ios-sdk/pull/1361)); Element X Android allowed
device-to-device transfer of its store, producing an unusable setup
([element-x-android#3465](https://github.com/element-hq/element-x-android/issues/3465)); a migrated phone could never complete verification
([element-x-android#2356](https://github.com/element-hq/element-x-android/issues/2356)); restored Riot was broken
([riot-android#1839](https://github.com/element-hq/riot-android/issues/1839)). The server-side analogue (a homeserver rolled back from
backup re-issues one-time keys) is [element-meta#2155](https://github.com/element-hq/element-meta/issues/2155).

**Evidence.** [element-web#3822](https://github.com/element-hq/element-web/issues/3822), [riot-android#949](https://github.com/element-hq/riot-android/issues/949), [element-ios#5498](https://github.com/element-hq/element-ios/issues/5498),
[matrix-ios-sdk#1361](https://github.com/matrix-org/matrix-ios-sdk/pull/1361), [element-x-android#3465](https://github.com/element-hq/element-x-android/issues/3465), [element-x-android#2356](https://github.com/element-hq/element-x-android/issues/2356),
[riot-android#1839](https://github.com/element-hq/riot-android/issues/1839), [element-meta#2155](https://github.com/element-hq/element-meta/issues/2155).

**Design invariant (Fabric).**
1. The store holds a random instance ID and a monotonically increasing write
   counter; both are mirrored in a `ThisDeviceOnly`, non-synchronisable
   Keychain item and updated on each owner commit (batched so it is cheap).
2. On open, a store whose counter is behind the Keychain copy (rollback) or
   whose instance ID does not match (copied from another Mac or restored onto a
   new one) is untrusted for Olm: Fabric keeps read-only history for display,
   logs in as a new device and recovers keys from backup.
3. Store files are excluded from iCloud and are not placed in synced folders.

**Regression test.** Copy Fabric's data directory, exchange 10 Olm and Megolm
messages with nio, restore the copy, launch: assert Fabric detects the
rollback, does not send anything using the old Olm sessions or one-time keys,
logs in as a new device and decrypts history from backup. Copy the data
directory to a fresh macOS user (no Keychain item): assert the same.

---

## 10. SQLite BUSY errors and lock contention desynchronise state or freeze the app

Severity: major. Frequency: frequent at scale (thousands of Sentry events in
weeks, [matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362)). ARCHITECTURAL (connection and transaction
model).

**Symptom.** Sporadic "database is locked"; the in-memory timeline diverging
from the stored one (duplicated or missing events, panics); message search
failing with "database is locked"; sending blocked for minutes behind a big
transaction; deadlocks.

**Root cause.** Multiple connections and processes writing to SQLite with
implicit transaction upgrades, no or reverted busy timeouts, and long write
transactions; WAL enabled but still hitting BUSY in recovery and checkpoint
windows ([matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362)); Seshat search index locks
([element-web#13108](https://github.com/element-hq/element-web/issues/13108), [element-web#33376](https://github.com/element-hq/element-web/issues/33376)); a single save lock held for
minutes ([element-web#26892](https://github.com/element-hq/element-web/issues/26892)); holding a cache lock while awaiting a key query
([matrix-rust-sdk#2806](https://github.com/matrix-org/matrix-rust-sdk/pull/2806)); a "state store lock" protecting nothing
systematically ([matrix-rust-sdk#6384](https://github.com/matrix-org/matrix-rust-sdk/issues/6384)) needing several follow-ups
([matrix-rust-sdk#6478](https://github.com/matrix-org/matrix-rust-sdk/pull/6478), [matrix-rust-sdk#6555](https://github.com/matrix-org/matrix-rust-sdk/pull/6555)); deadlocks
([matrix-rust-sdk#508](https://github.com/matrix-org/matrix-rust-sdk/issues/508), [element-ios#4352](https://github.com/element-hq/element-ios/issues/4352)); crypto initialisation blocked on
pending room-key lookups ([matrix-js-sdk#5555](https://github.com/matrix-org/matrix-js-sdk/pull/5555)).

**Evidence.** [matrix-rust-sdk#5362](https://github.com/matrix-org/matrix-rust-sdk/issues/5362), [element-web#13108](https://github.com/element-hq/element-web/issues/13108),
[element-web#33376](https://github.com/element-hq/element-web/issues/33376), [element-web#26892](https://github.com/element-hq/element-web/issues/26892), [matrix-rust-sdk#2806](https://github.com/matrix-org/matrix-rust-sdk/pull/2806),
[matrix-rust-sdk#6384](https://github.com/matrix-org/matrix-rust-sdk/issues/6384), [matrix-rust-sdk#6478](https://github.com/matrix-org/matrix-rust-sdk/pull/6478), [matrix-rust-sdk#6555](https://github.com/matrix-org/matrix-rust-sdk/pull/6555),
[matrix-rust-sdk#508](https://github.com/matrix-org/matrix-rust-sdk/issues/508), [element-ios#4352](https://github.com/element-hq/element-ios/issues/4352), [matrix-js-sdk#5555](https://github.com/matrix-org/matrix-js-sdk/pull/5555),
[matrix-rust-sdk#6968](https://github.com/matrix-org/matrix-rust-sdk/pull/6968).

**Design invariant (Fabric).**
1. One writer connection per process, owned by a writer actor; write
   transactions start with `BEGIN IMMEDIATE`; `busy_timeout` is set; readers use
   separate connections and WAL snapshots.
2. Cross-process write exclusivity comes from the owner lock (mode 2), so BUSY
   on the writer is a bug signal (logged at `fault`), not a normal event.
3. No write transaction awaits the network or another lock; long jobs are
   chunked under a per-transaction time budget so sync and sending are never
   blocked behind them.
4. In-memory views are rebuilt from committed state on any write error rather
   than assumed to match.

**Regression test.** Stress: the agent reads continuously (simulating
notification lookups) while the app writes sync batches and a backup import
runs; assert zero BUSY errors surface, p99 write latency under budget, and the
in-memory timeline equals a fresh read from disk at the end.

---

## 11. The app keeps running with a broken crypto store, or treats transient errors as permanent

Severity: critical. Frequency: occasional. ARCHITECTURAL (error classification).

**Symptom.** With the crypto store returning AEAD errors, Element Android kept
sending messages whose keys were never shared; Element Web burned CPU logging
"failed to read or write to the crypto store" every 20 seconds; a closing
IndexedDB connection turned into a permanent "unable to decrypt" on specific
messages; "cannot create crypto" crashes.

**Evidence.** [element-android#8785](https://github.com/element-hq/element-android/issues/8785), [element-web#26703](https://github.com/element-hq/element-web/issues/26703),
[element-web#14174](https://github.com/element-hq/element-web/issues/14174), [element-web#23792](https://github.com/element-hq/element-web/issues/23792), [element-ios#7699](https://github.com/element-hq/element-ios/issues/7699),
[matrix-ios-sdk#1802](https://github.com/matrix-org/matrix-ios-sdk/issues/1802).

**Root cause.** Store errors were neither classified nor wired to behaviour:
fatal conditions did not stop sending, transient ones were recorded as final.

**Design invariant (Fabric).**
1. Store errors are typed: `transient` (busy, I/O retryable) is retried with
   backoff and never recorded as a decryption or send outcome; `fatal`
   (corruption, key mismatch, schema mismatch) stops sync and encrypted sends
   for the account and shows a recovery screen.
2. A send in an encrypted room never proceeds if key distribution failed for
   any reason (UTD file, mode 2).

**Regression test.** Inject a write failure into key distribution via a store
test hook: assert the message is not sent and shows a failure; inject a
corruption error at startup: assert the recovery screen and no network sends.

---

## 12. One undecodable stored value corrupts or stalls everything

Severity: major. Frequency: occasional. ARCHITECTURAL for a typed Swift model.

**Symptom.** State events returned with the wrong type after a deserialisation
failure; a single room with a custom join rule causing a permanent sync error
(CVE-2025-66622); "Unable to load session: invalid type"; a deserialisation bug
in crypto data requiring coordinated releases across six products.

**Root cause.** `filter_map` dropped a failed item so serialised and
deserialised arrays no longer lined up and `zip` silently misaligned them,
persisting wrong data ([matrix-rust-sdk#2244](https://github.com/matrix-org/matrix-rust-sdk/pull/2244)); custom enum variants could not
be re-serialised ([matrix-rust-sdk#5924](https://github.com/matrix-org/matrix-rust-sdk/pull/5924), missing backport
[matrix-rust-sdk#6512](https://github.com/matrix-org/matrix-rust-sdk/issues/6512)); crypto-store deserialisation bugs
([element-meta#2673](https://github.com/element-hq/element-meta/issues/2673)); invalid stored values ([element-web#26837](https://github.com/element-hq/element-web/issues/26837),
[element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816)); inconsistent membership content in IndexedDB
([matrix-js-sdk#4198](https://github.com/matrix-org/matrix-js-sdk/issues/4198)).

**Evidence.** [matrix-rust-sdk#2244](https://github.com/matrix-org/matrix-rust-sdk/pull/2244), [matrix-rust-sdk#5924](https://github.com/matrix-org/matrix-rust-sdk/pull/5924),
[matrix-rust-sdk#6512](https://github.com/matrix-org/matrix-rust-sdk/issues/6512), [element-meta#2673](https://github.com/element-hq/element-meta/issues/2673), [element-web#26837](https://github.com/element-hq/element-web/issues/26837),
[element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), [matrix-js-sdk#4198](https://github.com/matrix-org/matrix-js-sdk/issues/4198).

**Design invariant (Fabric).**
1. Persisted values round-trip losslessly: enums with open sets
   (join rules, history visibility, event types, algorithms) have an
   `unknown(String)` or raw-JSON case that serialises verbatim.
2. Batch decoding returns per-item results (`[Result<T, DecodeError>]`) that
   keep positions; a failed item is skipped and logged, never shifting the
   others.
3. The original JSON of every event is stored next to any decoded form.

**Regression test.** Create a room on tuwunel with `join_rule:
"org.example.custom"`, a custom history visibility and an event with an unknown
type and malformed content; assert sync continues, the room loads after a
restart, and the other state events keep their correct types.

---

## 13. Effects produced by the background process are invisible to the app

Severity: major. Frequency: frequent on Element iOS and Element X.
ARCHITECTURAL (inter-process propagation).

**Symptom.** Messages decrypted in notifications show as UTD in the app until
restart; verification requests received while backgrounded are lost;
messages sent from a notification appear in the wrong order; the NSE breaks
after signing out and in.

**Root cause.** Room keys received by the notification client were not
announced to the main process's redecryptor ([matrix-rust-sdk#4445](https://github.com/matrix-org/matrix-rust-sdk/issues/4445); Element X
worked around it by retrying decryption on foreground,
[element-x-ios#3628](https://github.com/element-hq/element-x-ios/pull/3628)); the SDK had no shared channel for state between
processes ([matrix-rust-sdk#2472](https://github.com/matrix-org/matrix-rust-sdk/issues/2472)); local echoes from the NSE were appended
before the sync responses they answered ([element-ios#5456](https://github.com/element-hq/element-ios/issues/5456)); NSE session
state went stale after re-login ([element-ios#3719](https://github.com/element-hq/element-ios/issues/3719)).

**Evidence.** [matrix-rust-sdk#4445](https://github.com/matrix-org/matrix-rust-sdk/issues/4445), [element-x-ios#3628](https://github.com/element-hq/element-x-ios/pull/3628),
[matrix-rust-sdk#2472](https://github.com/matrix-org/matrix-rust-sdk/issues/2472), [element-ios#5456](https://github.com/element-hq/element-ios/issues/5456), [element-ios#3719](https://github.com/element-hq/element-ios/issues/3719).

**Design invariant (Fabric).**
1. Everything the agent learns or does (keys, decrypted events, verification
   requests, sent events, read markers) is committed to the shared store; no
   state exists only in the agent's memory.
2. Each commit bumps the change counter and posts a Darwin notification; the
   app refreshes from the store on that notification and on activation, through
   the same change feed it uses for its own commits.
3. Events sent on behalf of the app by the agent are stored in the same outbox
   and timeline ordering rules as the app's own sends.

**Regression test.** With only the agent running, nio sends a message whose key
arrives late, starts a SAS verification and sends a message that is answered
from a notification action; then launch the app: assert the message shows
decrypted, the verification request is shown and can be completed, and the
reply appears in correct order, with no restart.

---

## 14. The background process leaks memory or misses its budget

Severity: major (missed notifications). Frequency: occasional. Local, but needs
budgets in tests.

**Symptom.** Only 2 of 10 notifications delivered because the NSE leaked memory
and was killed; background task objects leaking; a client object that can
never be dropped because a spawned task holds a strong reference, leaking about
1 MB per recreation in a long-running daemon.

**Evidence.** [element-x-ios#1923](https://github.com/element-hq/element-x-ios/issues/1923), [element-x-ios#1243](https://github.com/element-hq/element-x-ios/issues/1243),
[element-ios#5054](https://github.com/element-hq/element-ios/issues/5054), [matrix-rust-sdk#6573](https://github.com/matrix-org/matrix-rust-sdk/issues/6573).

**Root cause.** Reference cycles and unbounded caches in a process that runs
for a long time or under tight memory limits.

**Design invariant (Fabric).** The agent has explicit budgets enforced by
tests: resident memory under a fixed ceiling after 24 hours of simulated
traffic with no upward trend, near-zero CPU while idle on a long-poll, and no
retain cycles in objects recreated on handover (checked by weak-reference
assertions after teardown).

**Regression test.** Soak test: nio sends 10,000 messages over a simulated day
through the agent while ownership moves between agent and app 200 times;
sample RSS every minute and assert a flat trend and the ceiling; after each
handover assert the previous owner's client objects are deallocated.
