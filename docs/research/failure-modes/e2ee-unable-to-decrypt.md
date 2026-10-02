# Failure modes: E2EE "unable to decrypt" (UTD / UISI)

Scope: every way a message that should be readable ends up as "Unable to
decrypt", "Waiting for this message", `OLM.UNKNOWN_MESSAGE_INDEX`, "Duplicate
message index" or a withheld notice, across Element's clients, SDKs and
servers, and what Fabric must do by design so that each cause is impossible or
self-healing. Related files: `e2ee-multi-process-and-store-integrity.md`
(store loss, cross-process races), `e2ee-key-backup-recovery-secret-storage.md`
(backup import failures), `e2ee-verification-cross-signing.md` (trust and
shields).

## Overview

Digest match count: 1,343 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 480 | element-x-android | 36 |
| matrix-rust-sdk | 212 | hydrogen-web | 36 |
| element-android | 108 | matrix-ios-sdk | 34 |
| element-meta | 95 | riot-android | 28 |
| matrix-js-sdk | 92 | synapse | 25 |
| element-ios | 70 | matrix-react-sdk | 24 |
| element-x-ios | 57 | vodozemac | 20 |
| element-call | 12 | element-desktop | 8 |
| sliding-sync | 6 | | |

By year: 2016=46, 2017=70, 2018=41, 2019=58, 2020=129, 2021=128, 2022=184,
2023=214, 2024=274, 2025=136, 2026=63.

What dominates: element-web carries the bulk because the Element crypto team
filed rageshake-driven "UTD from X" investigations there (labels `Z-UISI`),
and because the legacy matrix-js-sdk crypto ran in the browser with
IndexedDB. From 2023 matrix-rust-sdk takes over as crypto moved to Rust (Element
R on web, Element X on mobile), and the issues become root-cause analyses of
the SDK rather than user reports.

How it evolved:

- 2016-2017 (Megolm launch): plumbing failures. New devices not encrypted for
  ([element-web#2156](https://github.com/element-hq/element-web/issues/2156), [element-web#2249](https://github.com/element-hq/element-web/issues/2249)), one unreachable server breaking a
  send ([element-web#2107](https://github.com/element-hq/element-web/issues/2107)), multi-tab races ([element-web#2325](https://github.com/element-hq/element-web/issues/2325)), one-time
  keys thrown away while messages were in flight ([element-web#2782](https://github.com/element-hq/element-web/issues/2782),
  [element-meta#2356](https://github.com/element-hq/element-meta/issues/2356)), emoji breaking JSON on Android ([riot-android#824](https://github.com/element-hq/riot-android/issues/824)), a
  decrypt-versus-key-arrival race ([element-web#5001](https://github.com/element-hq/element-web/issues/5001)). The umbrella "UISI bug"
  [element-web#2996](https://github.com/element-hq/element-web/issues/2996) (Jan 2017, 60 upvotes) lists about twenty distinct causes.
- 2018-2019: device-list sync bugs, key requests (gossiping) and the first
  key backup; UTDs are chronic but lower volume.
- 2020-2022: cross-signing rollout, the to-device retry epic
  ([element-meta#673](https://github.com/element-hq/element-meta/issues/673)), NSE-related UTDs on Element iOS ([element-ios#5426](https://github.com/element-hq/element-ios/issues/5426)),
  threads UTDs, withheld regressions, and the meta issue [element-meta#245](https://github.com/element-hq/element-meta/issues/245)
  (still open, 56 comments) that now indexes every known cause.
- 2023-2024 (peak, 274 items in 2024): migration to the Rust crypto stack
  brings new classes: cross-process wedging of Olm sessions
  ([matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110)), the one-time-key desync epic
  ([element-meta#2406](https://github.com/element-hq/element-meta/issues/2406)), the redecryption architecture ([matrix-rust-sdk#4189](https://github.com/matrix-org/matrix-rust-sdk/issues/4189)
  through to the event-cache redecryptor in 2025), sliding-sync to-device
  delivery ([sliding-sync#17](https://github.com/matrix-org/sliding-sync/issues/17), [matrix-rust-sdk#3993](https://github.com/matrix-org/matrix-rust-sdk/issues/3993)) and server-side
  to-device drops ([synapse#17117](https://github.com/element-hq/synapse/issues/17117)).
- 2025-2026: residual classes. Stale membership or device lists at send time
  ([element-meta#3315](https://github.com/element-hq/element-meta/issues/3315)), server drops ([synapse#19795](https://github.com/element-hq/synapse/issues/19795)), a one-time-key
  republish regression ([matrix-js-sdk#5501](https://github.com/matrix-org/matrix-js-sdk/issues/5501)) and redecryption gaps in
  focused, pinned and thread views.

The key observation: the same failure classes recur across three SDK
generations (legacy matrix-js-sdk, matrix-ios-sdk / matrix-android-sdk, and
matrix-rust-sdk). Recurrence across independent code bases means the causes
sit in the shape of the design (what is persisted, when, by whom, and in what
transaction), not in individual lines of code. Most of the modes below are
therefore classed ARCHITECTURAL.

Failure modes, ordered by severity times frequency:

1. Incoming to-device messages acknowledged before they are durably processed
2. Outgoing key distribution is fire-and-forget
3. The sender encrypts for a stale set of recipients
4. One-time keys desynchronise between client and server
5. Olm sessions wedge, and unwedging is incomplete
6. A second process reuses a Megolm outbound session (duplicate message index)
7. Late keys never trigger re-decryption everywhere the event is shown
8. Sync-implementation switches and connection resets drop to-device and device-list state
9. Remote-server failures during key claim or query are treated as permanent
10. History is not decryptable on new devices or for invitees, and expected UTDs are shown as errors
11. Decryption and to-device backlogs freeze the app
12. Wrong decryption context for threads, edits, relations and redactions
13. Strict or lossy parsing makes valid ciphertext undecryptable
14. Withheld and "verified devices only" handling bugs
15. UTDs are undiagnosable

---

## 1. Incoming to-device messages acknowledged before they are durably processed

Severity: critical. Frequency: chronic (2016-2026). ARCHITECTURAL.

**Symptom.** After the app is restarted, upgraded, killed in the background,
or runs alongside a second tab, some senders' messages stay "Unable to
decrypt" forever. Re-requesting keys does not help because the sender believes
the key was delivered.

**Root cause.** The sync token (`next_batch`, or the sliding-sync to-device
`since`) is persisted before every to-device event in the batch has been
decrypted and its effects (new Olm session, new Megolm session) persisted. On
restart the client syncs from the saved token, which acknowledges the batch
to the server; the server deletes those messages. Variants:

- matrix-js-sdk decrypted to-device events asynchronously from an in-memory
  queue and never persisted them; a restart during a 1,515-message backlog
  lost the room keys ([element-web#23113](https://github.com/element-hq/element-web/issues/23113), [element-meta#762](https://github.com/element-hq/element-meta/issues/762): "The sync token
  is persisted before all `to_device`s have been processed").
- Processing waited on `/keys/query` for the sender before persisting; a 7.5
  hour delay followed by a failed query marked the Olm message as a failure
  and dropped the room key ([element-web#24682](https://github.com/element-hq/element-web/issues/24682)).
- Two sync loops for the same device (two tabs, a background tab, a stray
  sliding-sync proxy poller) consume each other's to-device messages: one
  loop acknowledges and deletes messages the other never saw
  ([element-web#21039](https://github.com/element-hq/element-web/issues/21039), [element-call#170](https://github.com/element-hq/element-call/issues/170)). Element Web 1.11.x accidentally
  called the sliding-sync proxy endpoint on startup, so the proxy started
  polling with the user's token and stole to-device messages
  ([element-web#27426](https://github.com/element-hq/element-web/issues/27426)).
- Events decrypted in parallel get reordered beyond libolm's 40 skipped
  message keys, so keys are forgotten ([element-web#25723](https://github.com/element-hq/element-web/issues/25723)).
- The sliding-sync proxy deletes all to-device messages below the
  client-supplied position; if the proxy's sequence was reset (database
  dropped) the client's higher position silently deletes new messages
  ([sliding-sync#448](https://github.com/matrix-org/sliding-sync/issues/448)).

Server-side variants that a robust client must survive: Synapse dropped
federated to-device EDUs when a worker was unreachable and still returned 200
([synapse#17117](https://github.com/element-hq/synapse/issues/17117), fixed by propagating the error so the sender retries,
[synapse#17127](https://github.com/element-hq/synapse/pull/17127)); a replication bug sent an empty `POSITION` instead of
`RDATA` so synchrotrons never delivered 150 stored messages and then deleted
them ([synapse#19795](https://github.com/element-hq/synapse/issues/19795), open 2026); an oversized to-device EDU wedged all
outgoing federation to matrix.org for a week ([synapse#17035](https://github.com/element-hq/synapse/issues/17035)); federation
catch-up does not send to-device EDUs ([synapse#8691](https://github.com/element-hq/synapse/issues/8691)).

**Triggers.** App killed or upgraded mid-batch; OS background termination;
large backlogs after a night offline; two processes or tabs syncing; network
loss between receiving and processing; sliding-sync proxy usage; server
restarts and worker outages.

**Affected.** Element Web/Desktop (legacy and Rust), Element Android and iOS
(the meta issue notes "similar issue on android"), Element Call, the
sliding-sync proxy, Synapse. 2016 ([element-web#2711](https://github.com/element-hq/element-web/issues/2711)) to 2026.

**Fix history and recurrence.** Element Web moved to the Rust crypto stack,
which persists to-device results inside the crypto store transaction, and
closed [element-meta#762](https://github.com/element-hq/element-meta/issues/762) in 2024. Element Web shipped a single-tab lock
in 2023 to stop the two-tab stealing (users immediately reported that multiple
tabs stopped working, [element-web#26182](https://github.com/element-hq/element-web/issues/26182)). The sliding-sync
variants were fixed one at a time. The class recurred every time a new sync
path or process was added (tabs 2016, NSE 2022, proxy 2022-2024, simplified
sliding sync 2024), which marks it as a design flaw.

**Evidence.** [element-meta#762](https://github.com/element-hq/element-meta/issues/762), [element-web#23113](https://github.com/element-hq/element-web/issues/23113), [element-web#24682](https://github.com/element-hq/element-web/issues/24682),
[element-web#21039](https://github.com/element-hq/element-web/issues/21039), [element-web#27426](https://github.com/element-hq/element-web/issues/27426), [element-web#25723](https://github.com/element-hq/element-web/issues/25723),
[sliding-sync#448](https://github.com/matrix-org/sliding-sync/issues/448), [synapse#17117](https://github.com/element-hq/synapse/issues/17117), [synapse#17127](https://github.com/element-hq/synapse/pull/17127), [synapse#19795](https://github.com/element-hq/synapse/issues/19795),
[synapse#17035](https://github.com/element-hq/synapse/issues/17035), [element-web#2711](https://github.com/element-hq/element-web/issues/2711).

**Design invariant (Fabric).**
1. A to-device batch is applied in the same SQLite write transaction that
   stores the new to-device position. Either the batch's full effects (new
   Olm sessions, ratchet advances, inbound Megolm sessions, verification
   events, secrets) and the new position commit together, or neither does and
   the server re-delivers.
2. To-device events are processed strictly sequentially in server order. No
   parallel decryption of to-device events.
3. Processing never awaits the network. An event that needs more information
   (unknown sender device, pending `/keys/query`) is stored in a durable
   pending inbox inside the same transaction and re-processed later; it is
   never marked failed for lack of network.
4. Exactly one sync consumer exists per device across all processes, enforced
   by the single-owner lock (see the store-integrity file). No code path may
   call a different sync endpoint with the account's token.
5. Re-delivery is idempotent: applying the same batch twice changes nothing.

**Regression test.** Fault injection (process kill): a nio peer sends 50 new
Megolm sessions to Fabric while Fabric is stopped. Fabric starts with a test
hook that `SIGKILL`s the process after decrypting k of the n to-device events
(k sampled 0..n over 20 runs), before commit. After restart, assert all 50
inbound sessions exist and all 50 nio messages decrypt, and that the stored
to-device position never ran ahead of the applied events. Variant: a proxy
duplicates a sync response; assert no duplicate sessions and no Olm errors.
Variant: start the app and the agent with the lock disabled in a test build
and assert the guard trips (the lock is what prevents the loss).

---

## 2. Outgoing key distribution is fire-and-forget

Severity: critical. Frequency: frequent on bad networks; chronic 2016-2024.
ARCHITECTURAL (send pipeline).

**Symptom.** The sender sees their message as sent; recipients see "Waiting
for this message" indefinitely. Typical after sending on a train, in a dead
zone, during a server overload, or when the browser closed its database.

**Root cause.** The room event and the to-device messages carrying the Megolm
key are two independent HTTP requests with no durable link. Legacy
matrix-js-sdk called `sendToDevice` with no retry at all ("mildly terrified
that matrix-js-sdk calls sendToDevice 7 times ... no retry mechanism",
[matrix-js-sdk#1990](https://github.com/matrix-org/matrix-js-sdk/issues/1990)); 500s were never retried ([element-web#12851](https://github.com/element-hq/element-web/issues/12851)). Failures
queuing the key share were only logged, so a message nobody could decrypt was
sent anyway ([element-web#23792](https://github.com/element-hq/element-web/issues/23792): "better to show the user even a cryptic
error than to let them send a message that nobody will be able to decrypt").
Element Android sent the room event when connectivity returned without ever
sending the keys ([element-android#8245](https://github.com/element-hq/element-android/issues/8245), 12 upvotes; [element-android#7872](https://github.com/element-hq/element-android/issues/7872)).
On Element Web Rust, a message encrypted but not sent before a refresh became
a UTD on the sender's own screen because the local echo had a non-`$` event ID
that the Rust decryptor rejected ([element-web#27334](https://github.com/element-hq/element-web/issues/27334)).

**Triggers.** Network loss between encrypting and sending; 5xx or timeouts on
`PUT /sendToDevice`; app killed between the two requests; IndexedDB
connection closing; offline composition; overloaded servers.

**Affected.** Element Web (legacy, then Rust), Element Android (legacy and
Rust crypto), Element iOS; 2016 ([element-web#2562](https://github.com/element-hq/element-web/issues/2562): network blip during key
download stopped key sharing) to 2024.

**Fix history and recurrence.** matrix-js-sdk added a persistent to-device
queue with retries in 2022 ([matrix-js-sdk#2549](https://github.com/matrix-org/matrix-js-sdk/pull/2549), epic [element-meta#673](https://github.com/element-hq/element-meta/issues/673)
spanning web, Android and iOS); the Rust SDK shares room keys inside its send
queue before sending the event. Element Android's offline case stayed open
([element-android#8245](https://github.com/element-hq/element-android/issues/8245)). The failure recurred on each platform separately,
because each platform had its own send pipeline.

**Evidence.** [element-web#12851](https://github.com/element-hq/element-web/issues/12851), [matrix-js-sdk#1990](https://github.com/matrix-org/matrix-js-sdk/issues/1990), [element-meta#673](https://github.com/element-hq/element-meta/issues/673),
[matrix-js-sdk#2549](https://github.com/matrix-org/matrix-js-sdk/pull/2549), [element-android#6689](https://github.com/element-hq/element-android/issues/6689), [element-web#18639](https://github.com/element-hq/element-web/issues/18639),
[element-web#23792](https://github.com/element-hq/element-web/issues/23792), [element-android#8245](https://github.com/element-hq/element-android/issues/8245), [element-android#7872](https://github.com/element-hq/element-android/issues/7872),
[element-web#27334](https://github.com/element-hq/element-web/issues/27334), [element-web#2562](https://github.com/element-hq/element-web/issues/2562).

**Design invariant (Fabric).**
1. Key distribution is a durable outbox. For each outbound Megolm session the
   store records, per recipient device, a share state enum
   (`pending`, `sent(atIndex)`, `withheld(code)`), written in the same
   transaction that encrypts the room key.
2. A room event is sent only after every recipient device's share for the
   session it uses has reached `sent` or `withheld`. The send queue enforces
   this ordering; it survives restart.
3. To-device requests are retried with backoff until a 2xx or a permanent
   per-device failure. Each logical batch has a unique, persisted transaction
   ID reused only for retries of that same batch.
4. A failure to distribute keys becomes a visible send failure on the message
   with a retry action. It is never only logged.
5. A local echo is never fed to the decryptor; the plaintext of our own
   pending events is kept (encrypted at rest) in the outbox.

**Regression test.** Proxy fault injection: the proxy returns 500 for
`PUT /sendToDevice` three times, then passes. Fabric sends in a room with a nio
peer. Assert the room-event `PUT` happens only after a successful to-device
`PUT` for that session (proxy log ordering), and that nio decrypts without user
action. Variant: kill Fabric after the room key is encrypted and before any
request; restart; assert the message is delivered and decryptable. Variant:
network down, compose three messages, network up; assert all decrypt on nio.

---

## 3. The sender encrypts for a stale set of recipients

Severity: critical. Frequency: occasional but persistent (2016-2026).
ARCHITECTURAL (membership and device-list model).

**Symptom.** One recipient, or one recipient's newest device, cannot decrypt
anything from a particular sender, often starting right after they joined, were
invited, or logged in. Typical: the first message in a fresh DM is only
encrypted for the sender's own devices.

**Root cause.** The sender's view of "who is in the room and which devices
they have" lags the truth:

- Membership the client itself just changed is not yet in sync. A message sent
  immediately after `/invite` or `/createRoom` is encrypted without the
  invitee ([matrix-js-sdk#4291](https://github.com/matrix-org/matrix-js-sdk/issues/4291), [matrix-rust-sdk#3622](https://github.com/matrix-org/matrix-rust-sdk/issues/3622)); Synapse's
  `/members` can return outdated membership after `createRoom`
  ([synapse#18143](https://github.com/element-hq/synapse/issues/18143)); `/sync` and `/members` do not return current state in
  some DAG shapes ([synapse#16940](https://github.com/element-hq/synapse/issues/16940), [synapse#17050](https://github.com/element-hq/synapse/issues/17050)); lazy-loading caches a
  stale `leave` and ignores the out-of-band load ([synapse#19478](https://github.com/element-hq/synapse/issues/19478)).
- Device lists: the sender never re-queries a user who logged in a new device
  ([element-meta#2594](https://github.com/element-hq/element-meta/issues/2594), both same-server and federated); a full sync without a
  `since` token returns empty `device_lists`, so caches are never invalidated
  ([matrix-js-sdk#4591](https://github.com/matrix-org/matrix-js-sdk/issues/4591)); simplified sliding sync returns no device-list
  updates on a connection reset ([matrix-rust-sdk#3959](https://github.com/matrix-org/matrix-rust-sdk/issues/3959)); Synapse pruning of
  outbound device-list pokes relies on unspecced resync behaviour
  ([synapse#7173](https://github.com/element-hq/synapse/issues/7173)); device lists can drift from real room membership
  ([element-meta#2411](https://github.com/element-hq/element-meta/issues/2411), open since 2018).
- Sharing proceeds while a `/keys/query` is still in flight: Element X's first
  DM message shared the key with zero recipient devices ([element-x-ios#1275](https://github.com/element-hq/element-x-ios/issues/1275));
  a sender who had just joined shared only with themselves
  ([matrix-rust-sdk#5061](https://github.com/matrix-org/matrix-rust-sdk/issues/5061)).

**Triggers.** Bots or "create DM on first send" flows; recipients logging in
while the sender is offline; app restarts with full syncs; gappy syncs;
federation delays; leave and rejoin cycles; sliding-sync connection resets.

**Affected.** Element Web, Element X iOS and Android, Element Call, legacy
Android ([riot-android#863](https://github.com/element-hq/riot-android/issues/863), 2017), Synapse. 2016 ([element-web#2156](https://github.com/element-hq/element-web/issues/2156),
[element-web#3846](https://github.com/element-hq/element-web/issues/3846)) to 2026 ([element-meta#3315](https://github.com/element-hq/element-meta/issues/3315)).

**Fix history and recurrence.** Patched case by case: Element X now waits for
pending key queries before sharing; the Rust SDK clears device-list caches on
connection reset; matrix-js-sdk's invite race remains open. New sync modes
reintroduced the problem twice.

**Evidence.** [element-meta#2411](https://github.com/element-hq/element-meta/issues/2411), [element-meta#2594](https://github.com/element-hq/element-meta/issues/2594), [element-meta#3315](https://github.com/element-hq/element-meta/issues/3315),
[matrix-js-sdk#4291](https://github.com/matrix-org/matrix-js-sdk/issues/4291), [matrix-rust-sdk#3622](https://github.com/matrix-org/matrix-rust-sdk/issues/3622), [matrix-js-sdk#4591](https://github.com/matrix-org/matrix-js-sdk/issues/4591),
[matrix-rust-sdk#3959](https://github.com/matrix-org/matrix-rust-sdk/issues/3959), [element-x-ios#1275](https://github.com/element-hq/element-x-ios/issues/1275), [matrix-rust-sdk#5061](https://github.com/matrix-org/matrix-rust-sdk/issues/5061),
[synapse#18143](https://github.com/element-hq/synapse/issues/18143), [synapse#16940](https://github.com/element-hq/synapse/issues/16940), [synapse#7173](https://github.com/element-hq/synapse/issues/7173), [element-web#2156](https://github.com/element-hq/element-web/issues/2156).

**Design invariant (Fabric).**
1. Before sharing a room key, the recipient set is authoritative: any
   membership change Fabric itself performed (invite, kick, createRoom with
   invites) is applied to the local member set immediately, and the room's
   member list is refreshed from the server if its freshness is unknown.
2. Every user whose device list is dirty or was never queried has a completed
   `/keys/query` before the share; the wait is bounded and its expiry is a
   visible send failure, never a silent share to fewer devices.
3. Any loss of sync continuity (no `since`, sliding-sync connection reset,
   implementation switch, gappy sync with lazy loading) marks every tracked
   user's device list dirty.
4. Device lists of users in encrypted rooms are re-validated if they have not
   been refreshed within a bounded age before a send.
5. Outbound sessions rotate on any member leave or device removal, as per spec.

**Regression test.** tuwunel plus nio: Fabric creates a DM with the nio user
and sends a message within 10 ms of the `/createRoom` response (before sync
reflects the invite); nio joins; assert nio decrypts. Variant: nio logs in a
second device while Fabric is stopped; Fabric restarts with its store but a
deliberately discarded sync token (full sync); Fabric sends; assert the new nio
device decrypts. Variant (proxy): strip `device_lists.changed` once and advance
Fabric's clock past the re-validation age; assert Fabric re-queries before
sending.

---

## 4. One-time keys desynchronise between client and server

Severity: critical. Frequency: chronic, two epics (2017, 2024). ARCHITECTURAL
(transactional key state).

**Symptom.** Errors such as "One time key signed_curve25519:AAAA... already
exists" (sometimes as a modal on Element R iOS), clients hammering
`/keys/upload` at 20 Hz, and UTDs for the first message on any new Olm
session: the claimed one-time key has no private half on the device.

**Root cause.** The set of one-time keys is distributed state (private halves
on the device, public halves on the server) updated without a transactional
protocol:

- The client generates and uploads keys, then forgets it did so (crash before
  persisting, unsafe concurrent access to the store, idempotency failure on
  retry) ([matrix-rust-sdk#1415](https://github.com/matrix-org/matrix-rust-sdk/issues/1415), 35 comments; [element-x-ios#4371](https://github.com/element-hq/element-x-ios/issues/4371) 2025).
  Retrying regenerates different keys with the same key IDs, so the server
  rejects them and the client loops ([element-web#31790](https://github.com/element-hq/element-web/issues/31790), 2026: 20 Hz uploads
  caused a Synapse memory leak; [matrix-rust-sdk#6206](https://github.com/matrix-org/matrix-rust-sdk/pull/6206)).
- The client throws away private keys still published on the server
  (vodozemac caps stored keys at 5,000; there is no API to delete server
  copies) ([element-meta#2356](https://github.com/element-hq/element-meta/issues/2356), 2017; [element-meta#2406](https://github.com/element-hq/element-meta/issues/2406)).
- Ordering: generating new keys before processing pending pre-key messages
  discards the private key a sender just used ([element-web#2782](https://github.com/element-hq/element-web/issues/2782), 2016).
- Count semantics: Synapse started omitting `device_one_time_keys_count` when
  zero; Element Android only uploaded when the field was present, so new
  sessions never uploaded keys ([element-android#3725](https://github.com/element-hq/element-android/issues/3725)). In 2026 matrix-js-sdk
  passed an empty count map from two internal callers; crypto-wasm 18.5
  correctly read empty as zero and republished 50 keys per sync, growing to
  20,040 server-side keys and evicting private halves ([matrix-js-sdk#5501](https://github.com/matrix-org/matrix-js-sdk/issues/5501)).
- Server rollback re-issues an already-claimed key ([element-meta#2155](https://github.com/element-hq/element-meta/issues/2155)).
- Library migration: vodozemac's libolm-pickle import was off by one in the
  key-ID counter, overwriting the newest published key's private half
  ([vodozemac#382](https://github.com/matrix-org/vodozemac/issues/382), fixed [vodozemac#383](https://github.com/matrix-org/vodozemac/pull/383)).
- Fallback keys cycled too quickly ([matrix-rust-sdk#3127](https://github.com/matrix-org/matrix-rust-sdk/issues/3127)); a claim racing an
  upload can hand out one key twice (spec issue cited in [element-meta#2406](https://github.com/element-hq/element-meta/issues/2406)).

**Triggers.** Crash or kill between generate, persist and upload; two processes
sharing an account; long offline periods; server database restore; SDK
upgrades and pickle migrations; response-shape quirks.

**Affected.** riot-android ([riot-android#1289](https://github.com/element-hq/riot-android/issues/1289), 2017), Element Android,
Element X iOS, Element Web (legacy and Rust), matrix-js-sdk third-party
clients, vodozemac. 2016-2026.

**Fix history and recurrence.** Each instance patched: process to-device
before generating keys (2017), handle missing count (2021), cache invalidation
after "already exists" (2026), counter fix (2026). The epic
[element-meta#2406](https://github.com/element-hq/element-meta/issues/2406) proposed a server-side checksum because the class keeps
recurring.

**Evidence.** [matrix-rust-sdk#1415](https://github.com/matrix-org/matrix-rust-sdk/issues/1415), [element-x-ios#4371](https://github.com/element-hq/element-x-ios/issues/4371),
[element-meta#2406](https://github.com/element-hq/element-meta/issues/2406), [element-meta#2155](https://github.com/element-hq/element-meta/issues/2155), [element-meta#2356](https://github.com/element-hq/element-meta/issues/2356),
[element-web#2782](https://github.com/element-hq/element-web/issues/2782), [riot-android#1289](https://github.com/element-hq/riot-android/issues/1289), [element-android#3725](https://github.com/element-hq/element-android/issues/3725),
[matrix-js-sdk#5501](https://github.com/matrix-org/matrix-js-sdk/issues/5501), [element-web#31790](https://github.com/element-hq/element-web/issues/31790), [vodozemac#382](https://github.com/matrix-org/vodozemac/issues/382),
[matrix-rust-sdk#6206](https://github.com/matrix-org/matrix-rust-sdk/pull/6206), [matrix-rust-sdk#3127](https://github.com/matrix-org/matrix-rust-sdk/issues/3127).

**Design invariant (Fabric).**
1. One-time and fallback keys move through persisted states
   (`generated`, `uploading`, `published`, `consumed`). Private halves are
   committed before the upload request is built; a retry after a crash
   re-uploads exactly the stored keys.
2. "Already exists" with identical content is success; with different content
   it is a fault: stop uploading, reload the account from the store, log at
   `fault`. Uploads are rate-limited.
3. The server count is typed `OneTimeKeyCounts?`: it is read only from a
   complete sync response (where the spec says an absent field means zero) and
   is never synthesised by internal callers; `nil` means "no information" and
   never triggers an upload.
4. Pending pre-key messages in a batch are processed before any new keys are
   generated in that batch.
5. A private one-time key is deleted only after the inbound session it created
   is committed. The previous fallback key is kept until a replacement is
   published and a grace period has passed.
6. Fabric's own Olm implementation is checked against vodozemac for key-ID
   allocation.

**Regression test.** Fault injection: kill Fabric after new keys are persisted
and before the upload response; restart; assert the same key IDs and public
keys are re-uploaded, no "already exists" loop, and at most one upload per
batch. nio claims every published key in turn (exhausting OTKs, then the
fallback key) and sends pre-key messages; assert all decrypt. Proxy variant:
omit `device_one_time_keys_count` on syncs with to-device events; assert
uploads follow the spec semantics and stay bounded (no growth over 100 syncs).

---

## 5. Olm sessions wedge, and unwedging is incomplete

Severity: critical. Frequency: occasional, chronic (2016-2026). ARCHITECTURAL
(persistence and concurrency of ratchet state).

**Symptom.** All messages from one particular device become undecryptable
(`OLM.BAD_MESSAGE_MAC`, "the secure channel with the sender was corrupted"),
and keep failing after the wedge is "fixed" because the Megolm session in use
was only ever shared over the broken channel.

**Root cause.** The Double Ratchet is strictly one-to-one and stateful; any
fork or rollback of the session state breaks it:

- Two processes with separate caches advance the same session: Element X's NSE
  could not find a session the app had just updated, failed, and marked it
  wedged ([matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110), fixed by clearing caches,
  [matrix-rust-sdk#3338](https://github.com/matrix-org/matrix-rust-sdk/pull/3338)); Element iOS has the same bug
  ([element-ios#7790](https://github.com/element-hq/element-ios/issues/7790)).
- Clients encrypted two Olm messages with the same ratchet key and chain
  index: 118 duplicates across 8 users from Element iOS, Cinny and Element
  Desktop in one server-side analysis ([element-meta#2302](https://github.com/element-hq/element-meta/issues/2302)); browsers'
  relaxed IndexedDB durability can lose a session write on crash.
- An update to a session was not persisted ([matrix-rust-sdk#3975](https://github.com/matrix-org/matrix-rust-sdk/issues/3975)); crash or
  power loss after sending but before the write lands
  ([matrix-rust-sdk#3354](https://github.com/matrix-org/matrix-rust-sdk/issues/3354), open).
- Restoring a device or browser from backup rolls the ratchet back while the
  other side moved on ([element-web#3822](https://github.com/element-hq/element-web/issues/3822), 2017).
- Parallel decryption reordered messages past the skipped-key limit
  ([element-web#25723](https://github.com/element-hq/element-web/issues/25723)).
- Unwedging creates a new session and sends `m.dummy`, but existing Megolm
  sessions are not re-shared, so the sender keeps using a session the
  receiver never got ([element-meta#2389](https://github.com/element-hq/element-meta/issues/2389), [element-meta#1992](https://github.com/element-hq/element-meta/issues/1992));
  unwedging does nothing if the broken session was the first one
  ([matrix-rust-sdk#3427](https://github.com/matrix-org/matrix-rust-sdk/issues/3427)); session selection uses creation time, not last
  successful decryption as the spec says ([matrix-rust-sdk#3356](https://github.com/matrix-org/matrix-rust-sdk/issues/3356)).

**Triggers.** Multiple processes (NSE, share extension, tabs), crashes and power
loss, backup restores, reordering, Element Call's to-device traffic
([element-call#836](https://github.com/element-hq/element-call/issues/836)).

**Affected.** riot-android 2016 ([riot-android#799](https://github.com/element-hq/riot-android/issues/799)), Element Web from 2016
([element-web#2330](https://github.com/element-hq/element-web/issues/2330)), Element iOS, Element X iOS and Android, Cinny; the meta
issue [element-meta#2310](https://github.com/element-hq/element-meta/issues/2310) is open.

**Fix history and recurrence.** Cache invalidation (2024), re-sharing after a
wedge (partial, 2024), durability fixes proposed but open. Recurred with every
multi-process design.

**Evidence.** [element-meta#2310](https://github.com/element-hq/element-meta/issues/2310), [matrix-rust-sdk#3110](https://github.com/matrix-org/matrix-rust-sdk/issues/3110),
[matrix-rust-sdk#3975](https://github.com/matrix-org/matrix-rust-sdk/issues/3975), [matrix-rust-sdk#3354](https://github.com/matrix-org/matrix-rust-sdk/issues/3354), [element-meta#2302](https://github.com/element-hq/element-meta/issues/2302),
[element-ios#7790](https://github.com/element-hq/element-ios/issues/7790), [element-web#25723](https://github.com/element-hq/element-web/issues/25723), [element-web#3822](https://github.com/element-hq/element-web/issues/3822),
[element-meta#2389](https://github.com/element-hq/element-meta/issues/2389), [element-meta#1992](https://github.com/element-hq/element-meta/issues/1992), [matrix-rust-sdk#3427](https://github.com/matrix-org/matrix-rust-sdk/issues/3427),
[matrix-rust-sdk#3356](https://github.com/matrix-org/matrix-rust-sdk/issues/3356), [riot-android#799](https://github.com/element-hq/riot-android/issues/799).

**Design invariant (Fabric).**
1. Every Olm encrypt or decrypt is a read-modify-write inside one SQLite write
   transaction held by the single crypto owner; no session is ever advanced
   from a cached copy that another connection might have changed.
2. Durability before release: the advanced session state commits (crypto
   database in WAL with `synchronous=FULL`) before the ciphertext is handed to
   the network outbox or the decrypted plaintext is acted upon.
3. On an undecryptable Olm message, Fabric creates a new session (even when it
   has no prior session with that device), sends `m.dummy`, and marks every
   active outbound Megolm session as needing re-share to that device, rate
   limited per device. Session choice follows the spec (most recent
   successful decryption).
4. A rolled-back or cloned store is detected and never used for Olm (see the
   store-integrity file, snapshot restore).

**Regression test.** Fault injection: Fabric and nio exchange 20 Olm-encrypted
to-device messages; a test hook kills Fabric immediately after a session
advance is committed but before the outbox sends; restart; assert the outbox
resends the same ciphertext and nio decrypts all later messages. Rollback
variant: snapshot Fabric's data directory, exchange 10 messages, restore the
snapshot; assert Fabric refuses to use the restored Olm state (new device),
and that nio never receives a message encrypted with a rolled-back ratchet.
Unwedge variant: delete Fabric's Olm session with nio via a test hook; nio
sends; assert Fabric sends `m.dummy` and that the next Megolm session Fabric
uses is shared to nio over the new channel.

---

## 6. A second process reuses a Megolm outbound session (duplicate message index)

Severity: critical (permanent UTD on other clients, flagged as a possible
replay attack). Frequency: recurring 2016-2024. ARCHITECTURAL (process model).

**Symptom.** "Unable to decrypt: Duplicate message index, possible replay
attack" for the message sent right after using the iOS share extension, a
notification reply, or Siri; or random messages on Element Desktop. Some
clients decrypt it, Element Web refuses forever.

**Root cause.** A second process (share extension, NSE answering key requests)
loaded the outbound Megolm session, encrypted with it, and did not advance the
main app's copy, so the next message reused the index. The Element iOS share
extension bug was fixed in 2021 ([element-ios#4104](https://github.com/element-hq/element-ios/issues/4104), [matrix-ios-sdk#1044](https://github.com/matrix-org/matrix-ios-sdk/pull/1044)),
returned in 2023 ([element-ios#7376](https://github.com/element-hq/element-ios/issues/7376), [element-ios#7499](https://github.com/element-hq/element-ios/issues/7499): "can break rooms
when session-ID is affected") and was finally "fixed" by deleting the share
extension, notification reply and Siri ([element-ios#7618](https://github.com/element-hq/element-ios/issues/7618): "Instead of
providing broken features ... we are going to remove them"). The NSE could
also encrypt in response to key requests, corrupting ratchet positions
([element-ios#7751](https://github.com/element-hq/element-ios/issues/7751)). Receivers raised the same error for innocent reasons:
retries of the same event on an overloaded server ([element-web#12855](https://github.com/element-hq/element-web/issues/12855)),
re-decryption after resume ([element-web#3712](https://github.com/element-hq/element-web/issues/3712)), and an edit decrypted before
its original ([matrix-ios-sdk#1408](https://github.com/matrix-org/matrix-ios-sdk/pull/1408)).

**Triggers.** Any feature that sends from outside the main process; retries;
re-decryption of previously decrypted events.

**Affected.** Element iOS 2021-2024, riot-android 2016 ([riot-android#764](https://github.com/element-hq/riot-android/issues/764)),
Element Desktop 2021 ([element-web#16428](https://github.com/element-hq/element-web/issues/16428)), Element Web.

**Fix history and recurrence.** Patched twice, then features removed. Element X
was redesigned to route sending through one process.

**Evidence.** [element-ios#4104](https://github.com/element-hq/element-ios/issues/4104), [matrix-ios-sdk#1044](https://github.com/matrix-org/matrix-ios-sdk/pull/1044), [element-ios#7376](https://github.com/element-hq/element-ios/issues/7376),
[element-ios#7499](https://github.com/element-hq/element-ios/issues/7499), [element-ios#7618](https://github.com/element-hq/element-ios/issues/7618), [element-ios#7751](https://github.com/element-hq/element-ios/issues/7751),
[element-web#16428](https://github.com/element-hq/element-web/issues/16428), [element-web#3712](https://github.com/element-hq/element-web/issues/3712), [element-web#12855](https://github.com/element-hq/element-web/issues/12855),
[matrix-ios-sdk#1408](https://github.com/matrix-org/matrix-ios-sdk/pull/1408), [riot-android#764](https://github.com/element-hq/riot-android/issues/764).

**Design invariant (Fabric).**
1. Only the current crypto owner encrypts. Any other component (the agent when
   the app owns sync, a notification "reply" action, a share service, a CLI)
   enqueues plaintext into a durable outbox that the owner drains.
2. The outbound session's next index is advanced and committed before the
   ciphertext leaves the transaction.
3. Receiver replay detection keys on `(session, index)` and records
   `(event_id, origin_server_ts)`; the same event decrypted again, or an edit
   and its original, is never a replay.

**Regression test.** Fault injection (two processes): run the app and the agent
against one store; using test hooks, make both try to send into the same room
500 times concurrently, including during an ownership handover; assert nio
decrypts every event and that no two events share `(session_id,
message_index)`. Receiver variant: replay an already-decrypted event through
sync twice and fetch it again via `/context`; assert it is shown once and never
flagged as a replay.

---

## 7. Late keys never trigger re-decryption everywhere the event is shown

Severity: major. Frequency: frequent, 2017-2026. ARCHITECTURAL (where
decryption state lives).

**Symptom.** A message stays UTD until the user clears the cache or restarts,
even though the key arrived seconds later. Variants: the room-list preview
says "Decryption error" while the timeline is fine; thread summaries, pinned
messages, permalinks, reply quotes and hidden custom events stay UTD.

**Root cause.** Re-decryption was implemented per view instead of at the data
layer, and the check-then-register sequence was racy:

- 2017: the decrypt failure was recorded after the key had already been
  stored, so no retry fired ([element-web#5001](https://github.com/element-hq/element-web/issues/5001)).
- Element Web hid pre-join UTDs and never re-showed them when keys arrived
  ([element-web#16983](https://github.com/element-hq/element-web/issues/16983)); Element R did not retry messages that arrived before
  their keys ([element-web#24489](https://github.com/element-hq/element-web/issues/24489)).
- Element X: UTDs never retried after keys arrived ([element-x-ios#3449](https://github.com/element-hq/element-x-ios/issues/3449),
  [matrix-rust-sdk#4189](https://github.com/matrix-org/matrix-rust-sdk/issues/4189)); fixed via the room-key stream
  ([matrix-rust-sdk#4348](https://github.com/matrix-org/matrix-rust-sdk/pull/4348)), which then missed keys arriving at almost the same
  moment ([matrix-rust-sdk#5474](https://github.com/matrix-org/matrix-rust-sdk/issues/5474)) and keys received by the notification
  process ([matrix-rust-sdk#4445](https://github.com/matrix-org/matrix-rust-sdk/issues/4445)); previews ([element-x-ios#1267](https://github.com/element-hq/element-x-ios/issues/1267)), replies
  ([matrix-rust-sdk#4196](https://github.com/matrix-org/matrix-rust-sdk/issues/4196)), thread summaries ([matrix-rust-sdk#5703](https://github.com/matrix-org/matrix-rust-sdk/issues/5703)), pinned
  events ([matrix-rust-sdk#5798](https://github.com/matrix-org/matrix-rust-sdk/issues/5798)), permalinks ([matrix-rust-sdk#6133](https://github.com/matrix-org/matrix-rust-sdk/issues/6133)) and
  non-standard event types ([matrix-rust-sdk#5447](https://github.com/matrix-org/matrix-rust-sdk/issues/5447)) each needed their own fix.
- The Rust SDK finally moved redecryption out of the timeline into the event
  cache ([matrix-rust-sdk#5746](https://github.com/matrix-org/matrix-rust-sdk/pull/5746), [matrix-rust-sdk#5869](https://github.com/matrix-org/matrix-rust-sdk/pull/5869), late 2025): a
  redesign after two years of per-view patches.
- Transient storage errors were recorded as permanent decryption failures
  ([element-web#14174](https://github.com/element-hq/element-web/issues/14174)).

**Triggers.** Keys arriving after events (normal after offline periods); keys
from backup; keys received by another process; any new view of events.

**Affected.** Element Web 2017-2024, Element X iOS and Android 2023-2026,
matrix-rust-sdk.

**Fix history and recurrence.** About fifteen separate fixes, then an
architectural move. Classic case of a design flaw.

**Evidence.** [element-web#5001](https://github.com/element-hq/element-web/issues/5001), [element-web#16983](https://github.com/element-hq/element-web/issues/16983), [element-web#24489](https://github.com/element-hq/element-web/issues/24489),
[element-x-ios#3449](https://github.com/element-hq/element-x-ios/issues/3449), [matrix-rust-sdk#4189](https://github.com/matrix-org/matrix-rust-sdk/issues/4189), [matrix-rust-sdk#4348](https://github.com/matrix-org/matrix-rust-sdk/pull/4348),
[matrix-rust-sdk#5474](https://github.com/matrix-org/matrix-rust-sdk/issues/5474), [matrix-rust-sdk#4445](https://github.com/matrix-org/matrix-rust-sdk/issues/4445), [element-x-ios#1267](https://github.com/element-hq/element-x-ios/issues/1267),
[matrix-rust-sdk#4196](https://github.com/matrix-org/matrix-rust-sdk/issues/4196), [matrix-rust-sdk#5703](https://github.com/matrix-org/matrix-rust-sdk/issues/5703), [matrix-rust-sdk#5798](https://github.com/matrix-org/matrix-rust-sdk/issues/5798),
[matrix-rust-sdk#6133](https://github.com/matrix-org/matrix-rust-sdk/issues/6133), [matrix-rust-sdk#5746](https://github.com/matrix-org/matrix-rust-sdk/pull/5746), [element-web#14174](https://github.com/element-hq/element-web/issues/14174).

**Design invariant (Fabric).**
1. Decryption state lives in the store. Every undecryptable event is recorded
   in a persistent index keyed by `(room, session_id)` with a reason enum.
2. Registering a UTD and storing a key are serialised by the store's writer:
   inserting a key and querying the UTD index for that session happen in one
   transaction, so a key can never slip between "failed" and "recorded".
3. Any key arrival from any source (to-device, forwarded, backup, import,
   another process writing the shared store) re-decrypts all indexed events
   for that session in one place, and publishes changes through one change
   feed that every consumer (timeline, room list, thread summaries, pinned
   events, focused timelines, reply quotes, notifications, search) observes.
   No consumer decrypts on its own.
4. Only definitive failures (unknown session, unknown index, withheld) are
   recorded; storage or transient errors are retried.

**Regression test.** Proxy fault injection: nio sends five messages in a new
Megolm session (one a thread reply, one replied to, one pinned); the proxy
holds back the sync containing the `m.room_key` for 10 s while room events
flow. Assert Fabric shows "waiting for key" for all five, then, once the key
arrives, that the timeline, room-list preview, thread summary, reply quote and
pinned list all show plaintext without restart. Multi-process variant: deliver
the key while the agent owns sync and the app is in the background; on
foreground the app shows plaintext. Race variant: deliver key and event in the
same batch in both orders, 100 iterations.

---

## 8. Sync-implementation switches and connection resets drop to-device and device-list state

Severity: major. Frequency: frequent during the sliding-sync era
(2022-2026). ARCHITECTURAL (sync model).

**Symptom.** UTDs after toggling sliding sync, after the app resets its sync
connection, or for a new device whose first to-device messages took 17 minutes
to arrive.

**Root cause.** Positions and semantics differ between sync implementations and
were mixed up: switching from simplified sliding sync back to the proxy reused
the other implementation's `since` token, so the proxy delivered no to-device
events ([matrix-rust-sdk#3993](https://github.com/matrix-org/matrix-rust-sdk/issues/3993)); a reset encryption-sync connection received
no device-list updates under Synapse's simplified sliding sync
([matrix-rust-sdk#3959](https://github.com/matrix-org/matrix-rust-sdk/issues/3959)); the proxy took 17 minutes to deliver a new client's
first to-device message ([sliding-sync#17](https://github.com/matrix-org/sliding-sync/issues/17)); sharing the position between the
encryption sync and the room sync across processes was racy and was disabled
([matrix-rust-sdk#2525](https://github.com/matrix-org/matrix-rust-sdk/pull/2525)); a stale sliding-sync `pos` lingered in the crypto
store ([matrix-rust-sdk#7016](https://github.com/matrix-org/matrix-rust-sdk/pull/7016)); the to-device extension could get stuck off,
so Element X forced it on and then blocked startup on to-device backlogs
([element-x-ios#681](https://github.com/element-hq/element-x-ios/issues/681)).

**Triggers.** Feature toggles, server upgrades between proxy and native
sliding sync, connection expiry (`M_UNKNOWN_POS`), process handover.

**Affected.** Element X iOS and Android, Element Web labs, matrix-rust-sdk,
sliding-sync proxy, Synapse; 2022-2026.

**Fix history and recurrence.** Each switch-related bug fixed when found;
recurring because positions were not namespaced.

**Evidence.** [matrix-rust-sdk#3993](https://github.com/matrix-org/matrix-rust-sdk/issues/3993), [matrix-rust-sdk#3959](https://github.com/matrix-org/matrix-rust-sdk/issues/3959),
[sliding-sync#17](https://github.com/matrix-org/sliding-sync/issues/17), [matrix-rust-sdk#2525](https://github.com/matrix-org/matrix-rust-sdk/pull/2525), [matrix-rust-sdk#7016](https://github.com/matrix-org/matrix-rust-sdk/pull/7016),
[element-x-ios#681](https://github.com/element-hq/element-x-ios/issues/681), [element-web#27426](https://github.com/element-hq/element-web/issues/27426), [sliding-sync#448](https://github.com/matrix-org/sliding-sync/issues/448).

**Design invariant (Fabric).**
1. Sync positions are stored per `(account, device, implementation,
   connection)` as distinct typed values (`SyncV2Token`,
   `SlidingSyncPos`, `ToDeviceSince`); a token from one implementation cannot
   be passed to another (the types forbid it).
2. Any discontinuity (implementation switch, reset connection, discarded
   token) runs one explicit "continuity lost" path: mark all tracked device
   lists dirty, and never reuse a to-device position across implementations.
3. Room sync and to-device processing are separate loops so a to-device backlog
   never blocks the room list, but only one process runs the to-device loop.

**Regression test.** tuwunel serves both `/v3/sync` and simplified sliding
sync. Fabric runs on v2; nio sends 20 room keys while Fabric switches to
sliding sync mid-stream; assert no UTDs. Variant: the proxy returns
`M_UNKNOWN_POS` once while nio adds a device; assert Fabric re-queries keys
and the new nio device decrypts the next message.

---

## 9. Remote-server failures during key claim or query are treated as permanent

Severity: major. Frequency: frequent on federated, busy or flaky servers.
ARCHITECTURAL (retry policy as state).

**Symptom.** Everyone on one server (720 devices on matrix.org in one case)
cannot read a new user's messages; or the app burns 100% CPU re-querying the
same dead users on every sync.

**Root cause.** `/keys/claim` to 1,204 devices took longer than Synapse's 10 s
federation timeout; the client treated "no keys returned" as "device has no
one-time keys" and never retried, permanently breaking E2EE to that server
([element-web#24138](https://github.com/element-hq/element-web/issues/24138), labelled Z-Chronic). The opposite failure: failed
`/keys/query` retried on every sync with no backoff, pinning CPU
([element-web#27867](https://github.com/element-hq/element-web/issues/27867)), made worse when Synapse stopped populating `failures`
([synapse#17498](https://github.com/element-hq/synapse/issues/17498), [synapse#17499](https://github.com/element-hq/synapse/pull/17499)). The Rust SDK re-claimed keys for depleted
devices on every message, making sending slow ([matrix-rust-sdk#281](https://github.com/matrix-org/matrix-rust-sdk/issues/281)).

**Triggers.** Large rooms, federation outages ([element-web#27378](https://github.com/element-hq/element-web/issues/27378),
[element-web#20670](https://github.com/element-hq/element-web/issues/20670)), busy servers, unreachable servers ([element-web#2107](https://github.com/element-hq/element-web/issues/2107)).

**Affected.** Element Web 2016-2024, matrix-rust-sdk, Synapse.

**Evidence.** [element-web#24138](https://github.com/element-hq/element-web/issues/24138), [element-web#27867](https://github.com/element-hq/element-web/issues/27867), [synapse#17498](https://github.com/element-hq/synapse/issues/17498),
[synapse#17499](https://github.com/element-hq/synapse/pull/17499), [matrix-rust-sdk#281](https://github.com/matrix-org/matrix-rust-sdk/issues/281), [element-web#27378](https://github.com/element-hq/element-web/issues/27378),
[element-web#20670](https://github.com/element-hq/element-web/issues/20670), [element-web#2107](https://github.com/element-hq/element-web/issues/2107), [matrix-rust-sdk#3687](https://github.com/matrix-org/matrix-rust-sdk/issues/3687).

**Design invariant (Fabric).**
1. Per remote device, key-claim and key-query results are an enum:
   `ok`, `noKeysAvailable` (retry after the device uploads or a long backoff),
   `transientFailure` (from timeouts, 5xx or the `failures` map; retry with
   exponential backoff and at the latest on the next send in an affected
   room).
2. Devices whose share failed transiently stay `pending` in the outbox (mode 2)
   until resolved.
3. Claims and queries are batched to stay inside a time budget, and retries are
   budgeted per user so idle CPU and request rate stay bounded.

**Regression test.** Proxy fault injection: for the first three
`/keys/claim` calls, return an empty `one_time_keys` for nio's device plus a
`failures` entry; assert Fabric retries and nio decrypts the message. Storm
variant: return a `failures` entry for one user on every `/keys/query`; over 10
simulated minutes of idle syncing assert fewer than 10 queries for that user
and idle CPU under the budget.

---

## 10. History is not decryptable on new devices or for invitees, and expected UTDs are shown as errors

Severity: major. Frequency: very frequent (the most-reported user-visible UTD
class). Partly ARCHITECTURAL (UTD classification and history sharing), partly
protocol.

**Symptom.** A newly logged-in device or a newly invited user sees a wall of
UTDs for history; users cannot tell "you were not in the room then" from "this
is broken".

**Root cause.** By design a device only receives keys for messages sent after
it existed and after it joined. Mitigations failed in several ways: no backup,
or the only device holding the keys was offline when the new device logged in
([element-meta#2421](https://github.com/element-hq/element-meta/issues/2421)); key-sharing on invite was not implemented in Element X
([element-x-ios#1496](https://github.com/element-hq/element-x-ios/issues/1496)) and Element X ignored keys other clients shared on
invite as "forwarded keys we didn't request" ([element-x-ios#1842](https://github.com/element-hq/element-x-ios/issues/1842)); keyshare
on invite started with the oldest sessions ([element-web#23778](https://github.com/element-hq/element-web/issues/23778)); full backup
restore was slow, so history came in minutes later ([element-meta#757](https://github.com/element-hq/element-meta/issues/757)). Pre-join
UTDs were labelled as errors ([element-meta#2449](https://github.com/element-hq/element-meta/issues/2449), [element-web#27356](https://github.com/element-hq/element-web/issues/27356),
[element-web#27589](https://github.com/element-hq/element-web/issues/27589)).

**Affected.** All Element clients, 2016 ([element-web#2713](https://github.com/element-hq/element-web/issues/2713),
[element-meta#647](https://github.com/element-hq/element-meta/issues/647), 118 upvotes) to 2026.

**Evidence.** [element-meta#647](https://github.com/element-hq/element-meta/issues/647), [element-meta#757](https://github.com/element-hq/element-meta/issues/757), [element-meta#2421](https://github.com/element-hq/element-meta/issues/2421),
[element-x-ios#1496](https://github.com/element-hq/element-x-ios/issues/1496), [element-x-ios#1842](https://github.com/element-hq/element-x-ios/issues/1842), [element-web#23778](https://github.com/element-hq/element-web/issues/23778),
[element-meta#2449](https://github.com/element-hq/element-meta/issues/2449), [element-web#27356](https://github.com/element-hq/element-web/issues/27356), [element-web#27589](https://github.com/element-hq/element-web/issues/27589),
[element-web#2713](https://github.com/element-hq/element-web/issues/2713).

**Design invariant (Fabric).**
1. Every UTD carries a computed reason enum: `keyNotYetReceived`,
   `sentBeforeThisDevice`, `sentBeforeJoin` (history not shared),
   `withheld(code)`, `backupAvailableNotYetFetched`,
   `sessionKnownButRatchetedPastIndex`, `olmChannelBroken`, `unknown`.
   Expected reasons render as a compact, non-alarming row; unexpected reasons
   render as an error with "why?" details.
2. When a backup key is available, missing or too-ratcheted sessions are
   fetched from backup on demand (visible room first) and in a background full
   restore (see the backup file).
3. History-sharing keys (MSC3061 / MSC4268 bundles) are accepted only per the
   protocol's rules from the inviter, and are logged as such.

**Regression test.** tuwunel, nio and two Fabric devices: Fabric A (with
backup) and nio exchange 30 messages; Fabric B logs in later; assert B
decrypts all 30 from backup and labels nothing as an error. Invite variant:
Fabric invites a newly registered nio user into a room with `shared` history;
assert nio's view of pre-invite messages matches the configured sharing, and
that Fabric renders the pre-join gap on its own second device as expected
UTDs.

---

## 11. Decryption and to-device backlogs freeze the app

Severity: major (performance). Frequency: frequent on large accounts.
ARCHITECTURAL (persistence of plaintext, scheduling).

**Symptom.** On launch, encrypted history takes 5-15 minutes to appear,
trickling in at about ten messages a second; the UI freezes while thousands of
UTDs are retried; a passphrase dialog is unusable for five minutes; another
session is unusable while it chews through 40,000 key requests.

**Root cause.** Element Web loaded 50 events per room from disk at startup and
decrypted every one again, each with its own IndexedDB transaction and an
`Event.decrypted` emission that recalculated badges and breadcrumbs
([element-web#13266](https://github.com/element-hq/element-web/issues/13266), maintainer analysis in comments); on 200 rooms that is
10,000 decryptions per launch. Large numbers of undecryptable messages made
sync appear to hang ([element-web#15994](https://github.com/element-hq/element-web/issues/15994)); the "ignore spam" guard regressed
([element-web#15714](https://github.com/element-hq/element-web/issues/15714)); Element Desktop Rust tight-looped on initial-sync UTDs
and blocked the UI ([element-web#32131](https://github.com/element-hq/element-web/issues/32131)); Realm I/O made each decryption 30 ms
instead of 5 ms ([element-ios#6239](https://github.com/element-hq/element-ios/issues/6239)). Element Desktop sent 31,550 key requests
for keys it could have got from backup, and the receiving session processed
them in FIFO order before any room keys ([element-desktop#1571](https://github.com/element-hq/element-desktop/issues/1571); also 1,291
requests in [element-web#23113](https://github.com/element-hq/element-web/issues/23113)). Spamming duplicate requests came from a
memory-store race ([matrix-js-sdk#495](https://github.com/matrix-org/matrix-js-sdk/pull/495)).

**Affected.** Element Web/Desktop 2017-2025, Element iOS, Element X (startup
blocked on to-device backlog, [element-x-ios#681](https://github.com/element-hq/element-x-ios/issues/681)).

**Evidence.** [element-web#13266](https://github.com/element-hq/element-web/issues/13266), [element-web#15994](https://github.com/element-hq/element-web/issues/15994), [element-web#15714](https://github.com/element-hq/element-web/issues/15714),
[element-web#32131](https://github.com/element-hq/element-web/issues/32131), [element-ios#6239](https://github.com/element-hq/element-ios/issues/6239), [element-desktop#1571](https://github.com/element-hq/element-desktop/issues/1571),
[element-web#23113](https://github.com/element-hq/element-web/issues/23113), [matrix-js-sdk#495](https://github.com/matrix-org/matrix-js-sdk/pull/495), [element-x-ios#681](https://github.com/element-hq/element-x-ios/issues/681),
[element-web#2157](https://github.com/element-hq/element-web/issues/2157).

**Design invariant (Fabric).**
1. Decrypted payloads are persisted (sealed at rest with the store key) and
   indexed; a cold start performs zero Megolm decryptions for events already
   decrypted.
2. Decryption work is a prioritised background queue (visible room, then room
   list previews, then the rest), batched so one transaction serves many
   sessions, and UI updates are coalesced per frame.
3. To-device processing stays serial, but cheap types are coalesced: duplicate
   `m.room_key_request`s and their cancellations collapse before processing, so
   a backlog of thousands cannot delay room keys by minutes.
4. Outgoing key requests are only sent when backup cannot help, are
   rate-limited, deduplicated per session, and cancelled when the key arrives.

**Regression test.** Benchmark on a seeded account (200 encrypted rooms x 50
messages via nio): measure cold start to first interactive frame and assert a
decryption counter stays at zero for already-decrypted events. Backlog test:
while Fabric is stopped, nio sends 5,000 `m.room_key_request`s and one
`m.room_key`; on start, assert the room key is applied within the budget (for
example 2 s) and its messages decrypt.

---

## 12. Wrong decryption context for threads, edits, relations and redactions

Severity: major. Frequency: occasional, clustered around threads (2022) and
edits. Local fixes, but rooted in the event model.

**Symptom.** "Mismatched room_id for inbound group session (expected
!room, was undefined)" in threads; a blank timeline when a thread root is UTD;
redacted messages shown as decryption errors; an edit whose original then
fails as a replay.

**Root cause.** Synapse strips `room_id` from events in sync responses,
including bundled `m.relations` latest-event payloads; Element Web re-added it
only for top-level events, so thread events reached the decryptor without a
room ID ([element-web#22094](https://github.com/element-hq/element-web/issues/22094), root cause in comments). A UTD thread root
crashed rendering ([element-web#24054](https://github.com/element-hq/element-web/issues/24054)); redacted encrypted events had no
algorithm and were shown as failures ([element-web#24084](https://github.com/element-hq/element-web/issues/24084), a replay of
[element-web#3744](https://github.com/element-hq/element-web/issues/3744) from 2017); edits and originals collided in replay
protection ([matrix-ios-sdk#1408](https://github.com/matrix-org/matrix-ios-sdk/pull/1408), [element-ios#5835](https://github.com/element-hq/element-ios/issues/5835)); one bad link in an
edit chain broke the chain ([element-android#7430](https://github.com/element-hq/element-android/issues/7430)); thread messages show as
UTD in the main timeline until the thread loads ([element-x-ios#4819](https://github.com/element-hq/element-x-ios/issues/4819)).

**Evidence.** [element-web#22094](https://github.com/element-hq/element-web/issues/22094), [element-web#24054](https://github.com/element-hq/element-web/issues/24054), [element-web#22151](https://github.com/element-hq/element-web/issues/22151),
[element-web#24084](https://github.com/element-hq/element-web/issues/24084), [element-web#3744](https://github.com/element-hq/element-web/issues/3744), [matrix-ios-sdk#1408](https://github.com/matrix-org/matrix-ios-sdk/pull/1408),
[element-ios#5835](https://github.com/element-hq/element-ios/issues/5835), [element-android#7430](https://github.com/element-hq/element-android/issues/7430), [element-x-ios#4819](https://github.com/element-hq/element-x-ios/issues/4819),
[element-web#24038](https://github.com/element-hq/element-web/issues/24038).

**Design invariant (Fabric).**
1. Decryption takes the room ID from the container the event came from (sync
   room, `/messages`, `/relations`, `/context` request path), passed as a
   typed `RoomId` parameter; a `room_id` inside the event body, if present,
   must match or the event is rejected.
2. Bundled aggregations, thread summaries and edit replacements go through the
   same decryption pipeline and UTD index as top-level events.
3. A redacted event is a distinct state (`redacted`) and never enters the
   decryptor.

**Regression test.** nio sends a thread root, a thread reply, an edit and a
redaction in an encrypted room. Fabric reads them via sync, `/relations` and
`/context`; a proxy strips `room_id` from bundled `m.relations` events. Assert
all decrypt, the redaction shows as redacted, and the edit applies without a
replay warning.

---

## 13. Strict or lossy parsing makes valid ciphertext undecryptable

Severity: major. Frequency: occasional, every era. ARCHITECTURAL for a
Codable-based Swift client (data model and signature verification).

**Symptom.** Messages with emoji, from users on IDN domains, from devices using
fallback keys, or after an upgrade or downgrade fail to decrypt; errors such
as "leading sigil is incorrect or missing", "missing field `algorithm`",
"VerifyingKey must be 32 bytes", BAD_MAC on fallback keys.

**Root cause.** Encoding and parsing mismatches between implementations: emoji
broke JSON parsing in 2016 ([element-web#2078](https://github.com/element-hq/element-web/issues/2078)) and Android-to-iOS decryption
in 2017 ([riot-android#824](https://github.com/element-hq/riot-android/issues/824)); Element iOS could not decrypt for unicode
domains ([element-ios#6157](https://github.com/element-hq/element-ios/issues/6157)); Element iOS verified fallback-key signatures
over a reconstructed `{key: ...}` dictionary instead of the received object
minus `signatures`/`unsigned`, so the new `fallback: true` field broke every
session from a fallback key ([element-ios#5120](https://github.com/element-hq/element-ios/issues/5120)); Element Web 1.11.19 rejected
every message on one install ("leading sigil", [element-web#24260](https://github.com/element-hq/element-web/issues/24260)); the Rust
decryptor rejected local echoes with non-`$` IDs ([element-web#27334](https://github.com/element-hq/element-web/issues/27334));
unexplained missing-field errors ([element-web#27868](https://github.com/element-hq/element-web/issues/27868)); downgrading Element
broke the store ([element-web#29774](https://github.com/element-hq/element-web/issues/29774)). Backup and forwarded-key formats had the
same strictness problems (see the backup file, [matrix-rust-sdk#3211](https://github.com/matrix-org/matrix-rust-sdk/issues/3211),
[element-meta#2338](https://github.com/element-hq/element-meta/issues/2338)).

**Evidence.** [element-web#2078](https://github.com/element-hq/element-web/issues/2078), [riot-android#824](https://github.com/element-hq/riot-android/issues/824), [element-ios#6157](https://github.com/element-hq/element-ios/issues/6157),
[element-ios#5120](https://github.com/element-hq/element-ios/issues/5120), [element-web#24260](https://github.com/element-hq/element-web/issues/24260), [element-web#27334](https://github.com/element-hq/element-web/issues/27334),
[element-web#27868](https://github.com/element-hq/element-web/issues/27868), [element-web#29774](https://github.com/element-hq/element-web/issues/29774), [matrix-rust-sdk#3211](https://github.com/matrix-org/matrix-rust-sdk/issues/3211),
[matrix-rust-sdk#3247](https://github.com/matrix-org/matrix-rust-sdk/issues/3247).

**Design invariant (Fabric).**
1. Signatures and MACs are always verified over the raw received JSON value
   (canonical JSON of the object minus `signatures` and `unsigned`), never
   over a re-encoded Codable model. Any signed or forwarded object keeps its
   unknown fields verbatim.
2. Canonical JSON and UTF-8 handling are byte-identical to the reference
   (checked against vodozemac and Python `canonicaljson`).
3. Decoders are lenient for fields the spec marks optional and for encodings
   seen in the wild, strict for security fields (key lengths, MACs), and a
   failure decoding one item never fails its batch.
4. The store refuses to open a schema newer than the binary supports (no
   downgrade corruption).

**Regression test.** nio and a vodozemac-driven Python peer upload device keys
and fallback keys that carry extra unknown fields; Fabric establishes Olm
sessions from both (including the fallback key after OTK exhaustion). nio sends
messages containing emoji, ZWJ sequences, RTL marks, lone combining characters
and escaped control characters; assert byte-identical plaintext on Fabric.
Property test: 10,000 random JSON objects canonicalised by Fabric and by Python
`canonicaljson` are byte-identical.

---

## 14. Withheld and "verified devices only" handling bugs

Severity: major. Frequency: occasional, with regressions (2019, 2022, 2024).
Local, but needs per-device share state in the data model.

**Symptom.** "Unable to decrypt: decryption key withheld" for messages that
should be readable; withheld messages later shown as generic UTDs; toggling
"never send to unverified devices" leaves recipients unable to read later
messages; the setting blocks the verification DM itself.

**Root cause.** A 2022 regression sent withheld notices for devices that should
have received keys ([element-web#23745](https://github.com/element-hq/element-web/issues/23745), 23 comments); Element R stopped showing
withheld reasons ([element-web#27653](https://github.com/element-hq/element-web/issues/27653)); UTDs are not updated when a withheld
notice arrives ([element-meta#2588](https://github.com/element-hq/element-meta/issues/2588)); toggling the blacklist option did not
re-share the current session to now-allowed devices ([element-web#9258](https://github.com/element-hq/element-web/issues/9258));
"send anyway" ignored the room setting ([element-web#9235](https://github.com/element-hq/element-web/issues/9235)); the global
setting applied to the auto-created verification DM, so the verification reply
was undecryptable ([element-web#13656](https://github.com/element-hq/element-web/issues/13656), [element-meta#532](https://github.com/element-hq/element-meta/issues/532)); confusing wording
of "blocked you" ([element-meta#2397](https://github.com/element-hq/element-meta/issues/2397)).

**Evidence.** [element-web#23745](https://github.com/element-hq/element-web/issues/23745), [element-web#27653](https://github.com/element-hq/element-web/issues/27653), [element-meta#2588](https://github.com/element-hq/element-meta/issues/2588),
[element-web#9258](https://github.com/element-hq/element-web/issues/9258), [element-web#9235](https://github.com/element-hq/element-web/issues/9235), [element-web#13656](https://github.com/element-hq/element-web/issues/13656),
[element-meta#532](https://github.com/element-hq/element-meta/issues/532), [element-meta#2397](https://github.com/element-hq/element-meta/issues/2397), [element-web#28737](https://github.com/element-hq/element-web/issues/28737).

**Design invariant (Fabric).**
1. Share state per `(outbound session, recipient device)` is the enum from
   mode 2; a policy change re-evaluates every active session and shares the
   key at the current index to newly allowed devices (or rotates).
2. Received withheld notices are stored per `(session, sender device)` and
   update the UTD reason of existing events immediately.
3. Verification traffic never depends on the room's sharing policy.

**Regression test.** Fabric enables "verified devices only"; sends to a room
with unverified nio; assert nio receives `m.room_key.withheld` with
`m.unverified`; disable the setting and send; assert nio decrypts the new
message. Verify nio (SAS) while the setting is on; assert verification
completes.

---

## 15. UTDs are undiagnosable

Severity: major (it is why the classes above took years). Frequency: every UTD
report. ARCHITECTURAL for logging.

**Symptom.** "It is impossible to trace to-device messages from
client->server->server->client" ([element-meta#558](https://github.com/element-hq/element-meta/issues/558)); every UTD report needed
logs from both sender and receiver ([element-meta#245](https://github.com/element-hq/element-meta/issues/245)); analytics had to be
added to count UTDs ([element-meta#2300](https://github.com/element-hq/element-meta/issues/2300)).

**Root cause.** No correlation identifiers on to-device messages until 2022
([matrix-js-sdk#2938](https://github.com/matrix-org/matrix-js-sdk/pull/2938), [element-android#7708](https://github.com/element-hq/element-android/issues/7708)), no record of which devices a
session was shared with ([element-android#8843](https://github.com/element-hq/element-android/issues/8843)), no sender device information
for UTDs ([element-meta#2467](https://github.com/element-hq/element-meta/issues/2467)), and logs that sometimes leaked content
(see the security file).

**Evidence.** [element-meta#558](https://github.com/element-hq/element-meta/issues/558), [element-meta#245](https://github.com/element-hq/element-meta/issues/245), [element-meta#2300](https://github.com/element-hq/element-meta/issues/2300),
[matrix-js-sdk#2938](https://github.com/matrix-org/matrix-js-sdk/pull/2938), [element-android#7708](https://github.com/element-hq/element-android/issues/7708), [element-android#8843](https://github.com/element-hq/element-android/issues/8843),
[element-meta#2467](https://github.com/element-hq/element-meta/issues/2467), [element-web#22016](https://github.com/element-hq/element-web/issues/22016).

**Design invariant (Fabric).**
1. Every outgoing to-device message carries `org.matrix.msgid`; every
   send and receive of a to-device message logs that ID, type, sender or
   recipient device (hashed with `privacy: .private(mask: .hash)`) and outcome.
2. Every Megolm share logs `session_id`, message index and the hashed recipient
   device set; every UTD logs `session_id`, sender device and reason.
3. A per-message "why can't I read this" panel shows the stored reason.
4. Logs never contain plaintext, keys or tokens (tested).

**Regression test.** Induce a UTD by deleting Fabric's copy of a session via a
test hook; export logs through `OSLogStore`; assert entries exist for the
share, the receipt and the UTD with matching session IDs, and that the known
test plaintext and the raw session key bytes appear nowhere in the export.

---

## Modes covered in other files

- Crypto store lost or evicted while credentials survive, causing new identity
  keys under the same device ID ([element-web#6808](https://github.com/element-hq/element-web/issues/6808), [element-x-ios#389](https://github.com/element-hq/element-x-ios/issues/389)):
  `e2ee-multi-process-and-store-integrity.md`.
- Backed-up keys failing to import (padding, missing fields):
  `e2ee-key-backup-recovery-secret-storage.md`.
- Shields and authenticity warnings on decrypted messages:
  `e2ee-verification-cross-signing.md`.
- Plaintext sent into encrypted rooms because encryption state was unknown:
  `security-privacy.md`.
