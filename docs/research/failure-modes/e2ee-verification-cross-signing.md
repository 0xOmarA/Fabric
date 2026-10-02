# Failure modes: E2EE verification, cross-signing and trust display

Scope: device and user verification (SAS emoji/decimal, QR, manual, recovery
key), cross-signing identity bootstrap, reset and publication, trust shields,
identity-change handling and the "verify this device" gate, across Element's
clients, SDKs and servers. Related files: `e2ee-key-backup-recovery-secret-storage.md`
(4S, recovery key), `e2ee-unable-to-decrypt.md` (UTDs), `security-privacy.md`
(authenticity and malicious servers).

## Overview

Digest match count: 1,741 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 752 | element-x-ios | 48 |
| element-android | 215 | hydrogen-web | 28 |
| element-ios | 170 | synapse | 27 |
| matrix-rust-sdk | 137 | matrix-ios-sdk | 17 |
| matrix-react-sdk | 92 | matrix-authentication-service | 16 |
| matrix-js-sdk | 79 | riot-android | 12 |
| element-meta | 65 | element-call | 5 |
| element-x-android | 63 | element-desktop, sydent, vodozemac | 4 each |
| sygnal | 3 | | |

By year: 2015=1, 2016=8, 2017=21, 2018=13, 2019=125, 2020=613, 2021=168,
2022=155, 2023=179, 2024=210, 2025=159, 2026=89.

What dominates: the 2020 spike (613) is the cross-signing launch in Element
Web 1.6 and RiotX: new verification UX, the secure-backup setup flow and
cross-signing trust all landed together. Element Web dominates because its
legacy JS crypto implemented verification separately from the mobile SDKs and
then re-implemented it on top of Rust (Element R, 2023-2024), producing two
rounds of regressions. 2024-2026 is driven by Element X making verification
mandatory and by the "invisible crypto" programme (identity pinning, blocking
sends to unverified devices), which turned silent trust bugs into hard
failures.

How it evolved:

- 2016-2018: per-device verification by fingerprint, blacklisting, "room
  contains unknown devices" dialogs ([element-web#8815](https://github.com/element-hq/element-web/issues/8815), [element-web#2143](https://github.com/element-hq/element-web/issues/2143));
  stale device lists ([riot-android#863](https://github.com/element-hq/riot-android/issues/863)); cross-signing proposed
  ([element-web#2714](https://github.com/element-hq/element-web/issues/2714), 50 upvotes).
- 2019: SAS verification ships; to-device propagation delays
  ([element-web#8376](https://github.com/element-hq/element-web/issues/8376)); keyshare requests cancelling verifications
  ([element-web#8798](https://github.com/element-hq/element-web/issues/8798)); old requests resurfacing ([element-web#9197](https://github.com/element-hq/element-web/issues/9197)).
- 2020: cross-signing rollout; resets leaving accounts broken
  ([element-web#13338](https://github.com/element-hq/element-web/issues/13338)); signature uploads failing ([element-web#12790](https://github.com/element-hq/element-web/issues/12790),
  [element-web#12973](https://github.com/element-hq/element-web/issues/12973)); "encrypted by an unverified device" while all are
  verified ([element-web#11910](https://github.com/element-hq/element-web/issues/11910)).
- 2021-2023: interop with third-party clients ([element-web#17180](https://github.com/element-hq/element-web/issues/17180)), event
  ordering ([element-web#21488](https://github.com/element-hq/element-web/issues/21488)), "upgrade encryption" destroying trust
  ([element-web#21370](https://github.com/element-hq/element-web/issues/21370)), Element R regressions.
- 2024-2026: Element X mandatory verification and identity reset flows
  ([element-x-android#3316](https://github.com/element-hq/element-x-android/issues/3316), [element-x-ios#3718](https://github.com/element-hq/element-x-ios/issues/3718)); sends blocked by unverified
  devices ([element-x-ios#3287](https://github.com/element-hq/element-x-ios/issues/3287)); "verification succeeds but does not verify"
  from failed secret requests ([element-web#33066](https://github.com/element-hq/element-web/issues/33066), [element-web#33636](https://github.com/element-hq/element-web/issues/33636),
  2026); interrupted resets that can never be retried ([element-web#34642](https://github.com/element-hq/element-web/issues/34642)).

Recurring themes: multi-step identity operations that are not atomic or
resumable; "success" shown before the trust graph actually changed; trust and
"needs verification" state computed once from incomplete data and never
recomputed; and device-list traffic patterns with no budget.

Failure modes, ordered by severity times frequency:

1. Verification reports success but the device stays unverified
2. Cross-signing bootstrap and reset are non-atomic and non-resumable
3. Unverified-device policy breaks or silently drops sends
4. The verification protocol state machine is fragile (races, ordering, stale requests, cancellations)
5. Trust shields are wrong or stale
6. "Verify this device" prompts are computed from incomplete state
7. Identity changes are not detected live
8. Device-list query storms and stale device lists in trust UI
9. Verification depends on fragile transports (DM creation, encryption policy, first sync)
10. Cross-client interoperability failures
11. Server-side cross-signing quirks the client must survive
12. Security properties of verification and key acceptance
13. Silent no-op and destructive secondary flows (manual verification, "upgrade encryption")
14. Verification UI crashes and dead ends

---

## 1. Verification reports success but the device stays unverified

Severity: critical (users cannot become verified, and Element's 2026 policy
stops unverified devices from sending, per the prompts quoted in the reports).
Frequency: occasional to frequent, recurring 2020-2026. ARCHITECTURAL.

**Symptom.** Both sides show the green "verified" screen after emoji or QR
verification, but the new device keeps asking to be verified, its messages
carry "encrypted by a device not verified by its owner", and repeating the
verification against any device never sticks.

**Root cause.** Completing the SAS or QR exchange is only the first of several
steps; the trust only exists once (a) a cross-signing signature for the device
is uploaded and accepted by the server, and (b) for self-verification the new
device receives the private cross-signing keys (and backup key) through
secret sharing and validates them. Element clients declared success after the
exchange and treated the rest as best-effort:

- Secret requests failed on a stale row: the Rust SDK tried to insert a new
  outgoing secret request while one for the same secret existed, hit an
  IndexedDB `ConstraintError`, and because verification state was persisted in
  the same transaction, that failed too; every later verification failed the
  same way ([element-web#27805](https://github.com/element-hq/element-web/issues/27805), 2024; again [element-web#33066](https://github.com/element-hq/element-web/issues/33066),
  [matrix-rust-sdk#6518](https://github.com/matrix-org/matrix-rust-sdk/issues/6518), fixed by upserting the request,
  [matrix-rust-sdk#6631](https://github.com/matrix-org/matrix-rust-sdk/pull/6631), 2026). Many duplicates: [element-web#33636](https://github.com/element-hq/element-web/issues/33636),
  [element-web#31620](https://github.com/element-hq/element-web/issues/31620), [element-web#30155](https://github.com/element-hq/element-web/issues/30155), [element-web#31305](https://github.com/element-hq/element-web/issues/31305).
- Verifying against a device that is itself unverified or lacks the secrets
  "succeeds" but transfers nothing ([element-meta#2642](https://github.com/element-hq/element-meta/issues/2642); the spec has no way to
  ask a device which secrets it holds); only half of history decrypted after a
  QR verification because the backup key never arrived ([element-web#17218](https://github.com/element-hq/element-web/issues/17218)).
- Signature uploads were rejected (`M_INVALID_SIGNATURE`,
  [element-web#12790](https://github.com/element-hq/element-web/issues/12790); `404 Unknown device`, [element-web#26011](https://github.com/element-hq/element-web/issues/26011)); "Retry" on
  the failure dialog did nothing ([element-web#13287](https://github.com/element-hq/element-web/issues/13287)).
- After migrating to a new phone, verification "completed" but the app asked
  again on every start and never decrypted ([element-x-android#2356](https://github.com/element-hq/element-x-android/issues/2356)); on
  Conduit, verification finished with a grey shield ([element-ios#5974](https://github.com/element-hq/element-ios/issues/5974)).

**Triggers.** Verifying against legacy or third-party clients, devices with
missing secrets, flaky networks during the post-verification phase, server
rejections, leftover state from earlier failed attempts.

**Affected.** Element Web/Desktop (legacy 2020-2021, Rust 2024-2026), Element
iOS, Element X Android, all homeservers.

**Fix history and recurrence.** Individual store bugs fixed; mitigation layers
(don't offer to verify with unverified devices) in [element-meta#2642](https://github.com/element-hq/element-meta/issues/2642); the
core issue (success decoupled from outcome) remains. Two years between the
first report of the ConstraintError and its fix.

**Evidence.** [element-web#33066](https://github.com/element-hq/element-web/issues/33066), [matrix-rust-sdk#6518](https://github.com/matrix-org/matrix-rust-sdk/issues/6518),
[matrix-rust-sdk#6631](https://github.com/matrix-org/matrix-rust-sdk/pull/6631), [element-web#27805](https://github.com/element-hq/element-web/issues/27805), [element-web#33636](https://github.com/element-hq/element-web/issues/33636),
[element-web#31620](https://github.com/element-hq/element-web/issues/31620), [element-web#30155](https://github.com/element-hq/element-web/issues/30155), [element-meta#2642](https://github.com/element-hq/element-meta/issues/2642),
[element-web#17218](https://github.com/element-hq/element-web/issues/17218), [element-web#12790](https://github.com/element-hq/element-web/issues/12790), [element-web#26011](https://github.com/element-hq/element-web/issues/26011),
[element-web#13287](https://github.com/element-hq/element-web/issues/13287), [element-x-android#2356](https://github.com/element-hq/element-x-android/issues/2356), [element-ios#5974](https://github.com/element-hq/element-ios/issues/5974).

**Design invariant (Fabric).**
1. A verification flow's terminal state is an enum that reflects outcome, not
   protocol progress: `verified` only after the signature Fabric uploaded is
   visible in a subsequent `/keys/query` (read-your-write) and, for
   self-verification, the received cross-signing and backup secrets validate
   against the published public keys. Intermediate states (`exchangeDone`,
   `awaitingSecrets`, `uploadingSignature`) are shown as "finishing" with a
   timeout that ends in a typed failure (`secretsNotReceived`,
   `signatureRejected(errcode)`, ...).
2. Outgoing secret requests are idempotent upserts keyed by secret name; a
   failure to persist a request never rolls back or loses the verification
   result.
3. A device that is unverified or lacks the self-signing key never offers
   itself as a verifier and answers verification requests with a clear
   cancellation reason.
4. Signature uploads and secret requests are durable outbox jobs retried until
   success or a permanent error.

**Regression test.** tuwunel with two Fabric devices and a Python driver built
on vodozemac (SAS plus secret send) as the third-party peer. Fabric B
self-verifies with the driver acting as device A: (a) driver sends no secrets;
assert B ends in `secretsNotReceived` within the timeout and then verifies
successfully against Fabric A (no leftover state blocks it); (b) a proxy drops
the response of `/keys/signatures/upload` once; assert retry and final
`verified` confirmed via `/keys/query`; (c) a proxy rejects the upload with
`M_INVALID_SIGNATURE`; assert a typed failure is shown.

---

## 2. Cross-signing bootstrap and reset are non-atomic and non-resumable

Severity: critical (accounts left permanently unable to verify or reset).
Frequency: occasional, recurring 2020-2026. ARCHITECTURAL (identity state
machine).

**Symptom.** After cancelling, refreshing, failing a password prompt or closing
the OAuth page during "reset", the account is stuck: every attempt to verify
or reset spins forever or reports a mismatched key; or the cross-signing keys
were never published so nobody can verify the account, while 4S happily holds
private keys that match nothing.

**Root cause.** Bootstrap and reset are long sequences across the network
(generate keys, user-interactive auth, upload public keys, store private keys
in 4S, set the default 4S key, create backup, sign backup, delete old backup,
delete dehydrated device) that run as a single in-memory promise chain with
destructive steps first:

- 2020: aborting halfway left 4S keys and cross-signing keys mismatched;
  "Key type master from getCrossSigningKey callback did not match"
  ([element-web#13338](https://github.com/element-hq/element-web/issues/13338), 20 comments, closed 2025).
- 2024: publishing the public keys failed (UIA unavailable with SSO); the app
  never retried, yet let the user store the private keys in 4S
  ([element-web#27253](https://github.com/element-hq/element-web/issues/27253)), producing an account where verification always fails
  ("the signing key is missing from the object that signed the message",
  [element-web#27252](https://github.com/element-hq/element-web/issues/27252)).
- 2026: an interrupted reset (approval page closed) wiped secret storage
  account data before uploading keys; the next reset deadlocked in
  `resetEncryption()` when that data was already empty, with no error
  handling around it, so the spinner and "do not close this window" stayed
  forever ([element-web#34642](https://github.com/element-hq/element-web/issues/34642), [matrix-js-sdk#5474](https://github.com/matrix-org/matrix-js-sdk/issues/5474)).
- Element X: reset stuck forever ([element-x-android#3316](https://github.com/element-hq/element-x-android/issues/3316)), a wrong password
  in the reset UIA left an endless spinner ([element-x-android#4280](https://github.com/element-hq/element-x-android/issues/4280)), still
  stuck after reset ([element-x-ios#3718](https://github.com/element-hq/element-x-ios/issues/3718)); MSC3861 servers could not reset at
  all until MAS added a flow ([matrix-authentication-service#1942](https://github.com/element-hq/matrix-authentication-service/issues/1942)).
- Resetting on one session was not noticed by others ([element-web#13056](https://github.com/element-hq/element-web/issues/13056));
  resetting secure storage gave "Unable to set up secret storage"
  ([element-web#15230](https://github.com/element-hq/element-web/issues/15230)).

**Triggers.** UIA or OAuth interruption, wrong password, refresh or crash
mid-flow, network errors, accounts with partial state from earlier bugs.

**Affected.** Element Web/Desktop 2020-2026, Element X iOS and Android
2024-2025, MAS-backed servers.

**Fix history and recurrence.** Each stuck path fixed after reports; the 2026
issue shows the 2020 shape returning six years later.

**Evidence.** [element-web#13338](https://github.com/element-hq/element-web/issues/13338), [element-web#27253](https://github.com/element-hq/element-web/issues/27253), [element-web#27252](https://github.com/element-hq/element-web/issues/27252),
[element-web#34642](https://github.com/element-hq/element-web/issues/34642), [matrix-js-sdk#5474](https://github.com/matrix-org/matrix-js-sdk/issues/5474), [element-web#34858](https://github.com/element-hq/element-web/issues/34858),
[element-x-android#3316](https://github.com/element-hq/element-x-android/issues/3316), [element-x-android#4280](https://github.com/element-hq/element-x-android/issues/4280), [element-x-ios#3718](https://github.com/element-hq/element-x-ios/issues/3718),
[matrix-authentication-service#1942](https://github.com/element-hq/matrix-authentication-service/issues/1942), [element-web#13056](https://github.com/element-hq/element-web/issues/13056),
[element-web#15230](https://github.com/element-hq/element-web/issues/15230), [element-web#22168](https://github.com/element-hq/element-web/issues/22168), [element-web#28112](https://github.com/element-hq/element-web/issues/28112).

**Design invariant (Fabric).**
1. Identity bootstrap and reset are a persisted, resumable state machine
   (`IdentityOperation`) whose current step is committed to the store before
   each network action; on launch an unfinished operation resumes or rolls
   forward.
2. Every step is idempotent, and steps are ordered so that nothing is
   destroyed until its replacement is generated, stored locally (sealed),
   uploaded and confirmed by a read-back: new keys first, then the new 4S
   default and re-encrypted secrets, then backup signing, and only then
   deletion of the old backup or dehydrated device.
3. User-interactive auth and OAuth approval are steps with explicit
   cancellation and timeout that return the machine to a consistent state
   with a typed reason; an incorrect password re-prompts.
4. Public key publication failures are retried until they succeed; Fabric
   never stores private cross-signing keys in 4S that are not the published
   ones (checked by comparing public keys).

**Regression test.** Fault injection at every step boundary: for each step k of
the reset sequence, kill Fabric (or cancel UIA) at k, relaunch, and assert the
account converges: the published master key equals the key in 4S, the default
4S key decrypts every secret, the backup (if any) is signed by the master key,
and an independent Python checker built on vodozemac confirms the signatures.
Also: wrong password at UIA re-prompts and does not leave a partial state.

---

## 3. Unverified-device policy breaks or silently drops sends

Severity: critical (message loss). Frequency: frequent after Element X 2024.
ARCHITECTURAL (send queue and policy model).

**Symptom.** In a room where a verified user has an unverified device,
messages "bluntly refuse to send" with no explanation and no retry; when two
messages are sent quickly, the first disappears entirely; the room list does
not show that sends are stuck; calls fail silently.

**Root cause.** The trust policy was evaluated inside the send path and its
outcome was an error, not a state: Element X failed the event with a generic
"Sending failed" and no resend action ([element-x-ios#3287](https://github.com/element-hq/element-x-ios/issues/3287)); a race lost the
first of two messages ([element-x-ios#3473](https://github.com/element-hq/element-x-ios/issues/3473): "We should never ever lose
messages"); failed sends were nearly invisible ([element-x-ios#4048](https://github.com/element-hq/element-x-ios/issues/4048),
[element-x-ios#4815](https://github.com/element-hq/element-x-ios/issues/4815)); voice calls failed with no warning
([element-x-android#7106](https://github.com/element-hq/element-x-android/issues/7106)). Earlier, the opposite: Element Web's "never send to
unverified devices" room setting was ignored by "Send anyway"
([element-web#9235](https://github.com/element-hq/element-web/issues/9235)).

**Affected.** Element X iOS and Android 2024-2026, Element Web 2019.

**Evidence.** [element-x-ios#3287](https://github.com/element-hq/element-x-ios/issues/3287), [element-x-ios#3473](https://github.com/element-hq/element-x-ios/issues/3473),
[element-x-ios#4048](https://github.com/element-hq/element-x-ios/issues/4048), [element-x-ios#4815](https://github.com/element-hq/element-x-ios/issues/4815), [element-x-android#7106](https://github.com/element-hq/element-x-android/issues/7106),
[element-web#9235](https://github.com/element-hq/element-web/issues/9235).

**Design invariant (Fabric).**
1. The result of evaluating trust policy for a send is a typed outcome stored
   on the queued event: `ok`, `withheldFrom(devices)`,
   `blocked(.verifiedUserHasUnverifiedDevices(users) |
   .identityChanged(users))`.
2. A blocked event stays in the per-room ordered queue with its reason and
   explicit actions (verify, acknowledge identity change, send anyway if policy
   allows); events are never dropped, and the queue state is visible in the
   room list.
3. Later events behind a blocked event wait in order; nothing is reordered or
   lost.

**Regression test.** A Python driver gives the nio user a verified identity in
Fabric's view, then adds an unverified device for that user. Fabric sends two
messages 5 ms apart. Assert both are queued as `blocked` with the right users,
that the room list shows an unsent indicator, and that after "send anyway" (or
verifying the device) both are delivered in order and decrypt on nio.

---

## 4. The verification protocol state machine is fragile

Severity: major. Frequency: frequent historically, still recurring.
ARCHITECTURAL (protocol handling).

**Symptom.** Spinners on both sides when both users press "verify by emoji";
"Verification cancelled" right after both confirm the emoji; a keyshare
request from a third device cancels an ongoing verification; months-old
verification requests pop up when an old client starts; after one cancelled
request every later request is cancelled immediately; "New login. Was this
you?" stays after verification.

**Root cause.** Ad-hoc event handlers instead of a total state machine:

- Concurrent `m.key.verification.start` not resolved per the spec's
  tie-break, so neither side sent `accept` ([element-web#26723](https://github.com/element-hq/element-web/issues/26723)).
- Events that decrypt out of order (a `ready` after a `start`) caused the
  whole flow to be cancelled ([element-web#21488](https://github.com/element-hq/element-web/issues/21488)).
- Unrelated to-device traffic (key requests) cancelled the verification UI
  ([element-web#8798](https://github.com/element-hq/element-web/issues/8798)).
- No expiry check on old requests ([element-web#9197](https://github.com/element-hq/element-web/issues/9197)).
- Cancellations ignored, so the next request was cancelled
  ([element-android#8806](https://github.com/element-hq/element-android/issues/8806)).
- Requests to multiple own devices were not cancelled on the others when one
  accepted ([element-android#4318](https://github.com/element-hq/element-android/issues/4318), [element-web#31620](https://github.com/element-hq/element-web/issues/31620)).
- Cancellation at the end of a successful flow ([element-web#18165](https://github.com/element-hq/element-web/issues/18165),
  [element-web#22908](https://github.com/element-hq/element-web/issues/22908)); stuck "waiting for partner" ([element-web#14997](https://github.com/element-hq/element-web/issues/14997),
  [element-web#15225](https://github.com/element-hq/element-web/issues/15225), [element-x-android#1189](https://github.com/element-hq/element-x-android/issues/1189)).
- Two fresh devices logging in at once auto-started verifying each other
  without user action ([element-web#25720](https://github.com/element-hq/element-web/issues/25720)).

**Affected.** Element Web 2019-2024, Element Android, Element X Android.

**Evidence.** [element-web#26723](https://github.com/element-hq/element-web/issues/26723), [element-web#21488](https://github.com/element-hq/element-web/issues/21488), [element-web#8798](https://github.com/element-hq/element-web/issues/8798),
[element-web#9197](https://github.com/element-hq/element-web/issues/9197), [element-android#8806](https://github.com/element-hq/element-android/issues/8806), [element-android#4318](https://github.com/element-hq/element-android/issues/4318),
[element-web#18165](https://github.com/element-hq/element-web/issues/18165), [element-web#22908](https://github.com/element-hq/element-web/issues/22908), [element-web#14997](https://github.com/element-hq/element-web/issues/14997),
[element-web#15225](https://github.com/element-hq/element-web/issues/15225), [element-x-android#1189](https://github.com/element-hq/element-x-android/issues/1189), [element-web#25720](https://github.com/element-hq/element-web/issues/25720).

**Design invariant (Fabric).**
1. Each verification flow (keyed by `transaction_id` or in-room `flow_id`) is
   an explicit state machine with a transition table that handles every event
   type in every state: duplicates are ignored, an early `ready` is buffered,
   concurrent starts follow the spec tie-break, and unexpected events cancel
   with the right code only when the spec requires it.
2. Requests older than 10 minutes, or more than 5 minutes in the future, are
   ignored, per spec.
3. When one own device accepts a request sent to several, the others receive
   `m.key.verification.cancel` with `m.accepted`.
4. Only events carrying the flow's ID affect it; key requests and other
   to-device traffic cannot.
5. Starting SAS always requires user action on both sides.

**Regression test.** Property-style test of the state machine against a
transition table with all permutations of event order and duplicates.
Interop: Fabric and nio both start SAS simultaneously (scripted to within 1
ms); assert completion. Proxy variant: reorder `ready` and `start`; deliver a
15-minute-old request on startup (assert ignored); nio cancels and immediately
re-requests (assert the new flow works).

---

## 5. Trust shields are wrong or stale

Severity: major (erodes trust; users ignore real warnings). Frequency: frequent,
2017-2026. ARCHITECTURAL (derived state and invalidation).

**Symptom.** Red room shield although everyone is verified, turning green only
after visiting the sessions screen; "encrypted by an unverified session" on
messages from verified sessions; every old message grey on a new verified
session; messages restored from key backup permanently flagged "authenticity
can't be guaranteed"; grey shield on messages in the current outbound session;
"encrypted by a deleted session" on one's own redacted message; blinking
shields.

**Root cause.** Shield state was computed at decryption time or cached in
views, from inputs that later change (device lists, cross-signing trust,
which copy of a Megolm key is held), and never recomputed:

- Element Android's room shield used cached device trust, refreshed only when
  the sessions screen loaded ([element-android#8046](https://github.com/element-hq/element-android/issues/8046), [element-android#8308](https://github.com/element-hq/element-android/issues/8308)).
- Per-message warnings were frozen at first decryption; the Rust SDK added
  re-decryption of non-UTD messages to clear warnings
  ([matrix-rust-sdk#4644](https://github.com/matrix-org/matrix-rust-sdk/pull/4644), 2025) and Element Web still lacks re-evaluation
  after verifying a user ([element-web#28102](https://github.com/element-hq/element-web/issues/28102)).
- Keys from backup or forwarding are inherently unauthenticated (the backup
  format has no sender authentication, MSC4048), so history decrypted from
  backup shows warnings forever ([element-web#14323](https://github.com/element-hq/element-web/issues/14323), 39 upvotes,
  [element-meta#2528](https://github.com/element-hq/element-meta/issues/2528), [element-web#14506](https://github.com/element-hq/element-web/issues/14506)); merging a better copy did not
  upgrade provenance (see the backup file).
- Messages from deleted devices lose sender information ([element-web#28061](https://github.com/element-hq/element-web/issues/28061)
  flaky test, 83 comments; [element-web#20475](https://github.com/element-hq/element-web/issues/20475)).

**Affected.** Element Web/Desktop, Element Android, Element X; 2017-2026.

**Evidence.** [element-android#8046](https://github.com/element-hq/element-android/issues/8046), [element-android#8308](https://github.com/element-hq/element-android/issues/8308),
[element-web#11910](https://github.com/element-hq/element-web/issues/11910), [element-web#17187](https://github.com/element-hq/element-web/issues/17187), [element-web#18505](https://github.com/element-hq/element-web/issues/18505),
[element-web#26695](https://github.com/element-hq/element-web/issues/26695), [element-web#14323](https://github.com/element-hq/element-web/issues/14323), [element-meta#2528](https://github.com/element-hq/element-meta/issues/2528),
[element-web#14506](https://github.com/element-hq/element-web/issues/14506), [matrix-rust-sdk#4644](https://github.com/matrix-org/matrix-rust-sdk/pull/4644), [element-web#28102](https://github.com/element-hq/element-web/issues/28102),
[element-web#20475](https://github.com/element-hq/element-web/issues/20475), [element-web#28061](https://github.com/element-hq/element-web/issues/28061), [element-web#27591](https://github.com/element-hq/element-web/issues/27591),
[element-meta#1887](https://github.com/element-hq/element-meta/issues/1887).

**Design invariant (Fabric).**
1. Per-message trust is a pure function of (session provenance enum:
   `direct`, `forwardedFromOwnVerifiedDevice`, `backup`, `import`;
   sender device keys recorded at decryption, including MSC4147
   `sender_device_keys`; current trust graph). It is stored as inputs, not as
   a computed shield.
2. Any change to an input (verification, identity change, device deletion,
   better key copy) emits an invalidation that recomputes affected messages
   and room shields through the same change feed as decryption.
3. Room-level shields derive from current device lists and are invalidated by
   device-list updates, never by visiting a screen.
4. Provenance can only be upgraded when a directly received key connects to
   the stored session (same session, ratchet consistent).

**Regression test.** nio (unverified device) sends three messages; Fabric
shows the unverified decoration. Fabric verifies the nio user via SAS: assert
decorations update without reload. A Python driver deletes nio's device:
assert old messages show "deleted device" with the recorded keys, not
"unverified". Backup variant: Fabric B gets a session from backup (provenance
`backup`), then nio sends a new message on the same session and B receives the
direct `m.room_key`; assert provenance upgrades and history decorations
change accordingly.

---

## 6. "Verify this device" prompts are computed from incomplete state

Severity: major (pushes users into resetting their identity). Frequency:
frequent, 2020-2026. ARCHITECTURAL (state derivation).

**Symptom.** A brand-new account is asked to "confirm your identity"; the
verify screen shows only "reset" for several seconds before "use another
device" appears; users with all sessions green are prompted at every start;
after registering and signing out without joining an encrypted room the next
login demands a reset.

**Root cause.** The UI derived "needs verification" from whatever the crypto
layer had at that instant, before the own-user `/keys/query` and 4S account
data had loaded; options appeared as data trickled in on big servers. Element
X Android showed the prompt on fresh accounts ([element-x-android#4952](https://github.com/element-hq/element-x-android/issues/4952),
[element-x-android#7724](https://github.com/element-hq/element-x-android/issues/7724); iOS [element-x-ios#3126](https://github.com/element-hq/element-x-ios/issues/3126), [element-x-ios#6158](https://github.com/element-hq/element-x-ios/issues/6158)), and
options appeared late with no loader so users chose reset
([element-x-android#5521](https://github.com/element-hq/element-x-android/issues/5521), S-Critical); Element Web prompted with all sessions
verified ([element-web#28517](https://github.com/element-hq/element-web/issues/28517)), did not verify the first SSO session
([element-web#27657](https://github.com/element-hq/element-web/issues/27657)), and required a reset for a never-set-up account
([element-web#28112](https://github.com/element-hq/element-web/issues/28112)).

**Evidence.** [element-x-android#4952](https://github.com/element-hq/element-x-android/issues/4952), [element-x-android#7724](https://github.com/element-hq/element-x-android/issues/7724),
[element-x-ios#3126](https://github.com/element-hq/element-x-ios/issues/3126), [element-x-ios#6158](https://github.com/element-hq/element-x-ios/issues/6158), [element-x-android#5521](https://github.com/element-hq/element-x-android/issues/5521),
[element-web#28517](https://github.com/element-hq/element-web/issues/28517), [element-web#27657](https://github.com/element-hq/element-web/issues/27657), [element-web#28112](https://github.com/element-hq/element-web/issues/28112),
[element-x-ios#647](https://github.com/element-hq/element-x-ios/issues/647).

**Design invariant (Fabric).**
1. Own identity status is an enum computed only after the first own-user
   `/keys/query` and the 4S account data are loaded:
   `loading`, `noIdentity` (bootstrap silently), `thisDeviceUnverified(options)`,
   `verified`, `identityChangedNeedsAction`.
2. The UI never shows a verification or reset prompt in `loading` or
   `noIdentity`, and the list of available methods is computed from loaded
   data (other verified devices with secrets, 4S present) at the same time.

**Regression test.** Fresh registration on tuwunel: assert no verification
prompt and that cross-signing is bootstrapped silently. Existing identity: a
proxy delays `/keys/query` by 10 s; assert a loading state, then the prompt
with all applicable options at once. Registered-then-signed-out account:
re-login does not demand a reset.

---

## 7. Identity changes are not detected live

Severity: major (security relevant). Frequency: occasional. ARCHITECTURAL.

**Symptom.** After the identity is reset from another session, this session
says "key storage out of sync" instead of locking the user out until restart;
contacts who reset their identity are not flagged, or flagged with an
incomprehensible message; a call participant disappears because their device
key changed.

**Root cause.** Identity changes were inferred from secondary symptoms and only
re-evaluated on restart ([element-x-ios#3717](https://github.com/element-hq/element-x-ios/issues/3717)); the "warn when a verified user
changes identity" behaviour did not exist until 2024 ([element-meta#2492](https://github.com/element-hq/element-meta/issues/2492));
the identity change message confused users ([element-x-android#4404](https://github.com/element-hq/element-x-android/issues/4404)); Element
Call trusted per-device Ed25519 keys and broke when they changed
([element-call#464](https://github.com/element-hq/element-call/issues/464)); other sessions did not notice a reset
([element-web#13056](https://github.com/element-hq/element-web/issues/13056)); users could not withdraw trust ([element-meta#1164](https://github.com/element-hq/element-meta/issues/1164)).

**Evidence.** [element-x-ios#3717](https://github.com/element-hq/element-x-ios/issues/3717), [element-meta#2492](https://github.com/element-hq/element-meta/issues/2492),
[element-x-android#4404](https://github.com/element-hq/element-x-android/issues/4404), [element-call#464](https://github.com/element-hq/element-call/issues/464), [element-web#13056](https://github.com/element-hq/element-web/issues/13056),
[element-meta#1164](https://github.com/element-hq/element-meta/issues/1164), [matrix-rust-sdk#4099](https://github.com/matrix-org/matrix-rust-sdk/issues/4099).

**Design invariant (Fabric).**
1. Every user's master key is pinned on first sight (trust on first use) and
   stored; each `/keys/query` result is compared against the pin and produces
   explicit states (`pinned`, `changedUnacknowledged`, `verifiedThenChanged`).
2. Own-identity change is detected on the same path and immediately moves the
   app to the identity-changed state without a restart.
3. Users can withdraw verification; the state machine supports it.

**Regression test.** A Python driver resets nio's cross-signing identity
(uploads a new master key); assert Fabric shows the change on the next sync
without restart and blocks or warns per policy. Own variant: Fabric device A
resets identity; device B immediately shows the identity-changed state.

---

## 8. Device-list query storms and stale device lists in trust UI

Severity: major (CPU, battery, server load). Frequency: occasional, severe when
hit. ARCHITECTURAL (request scheduling).

**Symptom.** `/keys/query` 60 times per second in an unverified session;
Element Desktop pegging 100% CPU re-querying dead users on every sync; member
session lists that never update under sliding sync, causing red warnings and
UTDs; "room contains unknown devices" with no devices listed.

**Root cause.** Device-list refresh was triggered by sync iterations or UI
reads rather than by dirtiness, with no deduplication of in-flight requests or
backoff on failures ([element-web#27165](https://github.com/element-hq/element-web/issues/27165), [element-web#27867](https://github.com/element-hq/element-web/issues/27867)); Synapse
stopped returning `failures`, so clients could not tell which users failed
([synapse#17498](https://github.com/element-hq/synapse/issues/17498)); sliding sync omitted updates ([element-web#27580](https://github.com/element-hq/element-web/issues/27580)); the
Rust SDK held a cache lock while awaiting a key query, stalling crypto
([matrix-rust-sdk#2806](https://github.com/matrix-org/matrix-rust-sdk/pull/2806)).

**Evidence.** [element-web#27165](https://github.com/element-hq/element-web/issues/27165), [element-web#27867](https://github.com/element-hq/element-web/issues/27867), [synapse#17498](https://github.com/element-hq/synapse/issues/17498),
[synapse#17499](https://github.com/element-hq/synapse/pull/17499), [element-web#27580](https://github.com/element-hq/element-web/issues/27580), [element-web#8815](https://github.com/element-hq/element-web/issues/8815),
[matrix-rust-sdk#2806](https://github.com/matrix-org/matrix-rust-sdk/pull/2806).

**Design invariant (Fabric).**
1. `/keys/query` is issued only for users marked dirty, batched, coalesced
   with in-flight requests, with per-user exponential backoff on failure
   (honouring `failures`), and never holding a lock across the request.
2. A budget assertion holds in tests: when idle, at most N key queries per
   minute.

**Regression test.** Proxy fault injection: return a `failures` entry for one
user on every `/keys/query`; run 10 simulated minutes of idle syncing; assert
fewer than 10 requests for that user, no request while another is in flight,
and idle CPU below the budget.

---

## 9. Verification depends on fragile transports

Severity: major. Frequency: occasional. ARCHITECTURAL (flow dependencies).

**Symptom.** Verifying a user with whom there is no DM sends an invite with no
messages, and the other side never sees a request; verification replies are
undecryptable because the verification DM inherited "never send to unverified
devices"; a new device on a large account is prompted to verify before its
first sync finishes and then spins; SAS requests take 30 seconds to arrive.

**Root cause.** In-room verification requires creating a DM and sending into
it; the request was sent before the room and invite propagated
([element-web#23819](https://github.com/element-hq/element-web/issues/23819), flaky test [element-web#27819](https://github.com/element-hq/element-web/issues/27819)); encryption policy
applied to verification ([element-web#13656](https://github.com/element-hq/element-web/issues/13656), [element-meta#532](https://github.com/element-hq/element-meta/issues/532),
[element-web#11709](https://github.com/element-hq/element-web/issues/11709)); verification was offered before to-device delivery
worked ([element-x-android#1075](https://github.com/element-hq/element-x-android/issues/1075)); to-device latency ([element-web#8376](https://github.com/element-hq/element-web/issues/8376)).

**Evidence.** [element-web#23819](https://github.com/element-hq/element-web/issues/23819), [element-web#27819](https://github.com/element-hq/element-web/issues/27819), [element-web#13656](https://github.com/element-hq/element-web/issues/13656),
[element-meta#532](https://github.com/element-hq/element-meta/issues/532), [element-web#11709](https://github.com/element-hq/element-web/issues/11709), [element-x-android#1075](https://github.com/element-hq/element-x-android/issues/1075),
[element-web#8376](https://github.com/element-hq/element-web/issues/8376).

**Design invariant (Fabric).**
1. Own-device verification uses to-device messages only.
2. In-room verification waits until the DM exists and the invite is confirmed
   in the room state before sending the request; failures are typed.
3. Sharing policy never applies to verification events.
4. Verification is offered only after the first sync that delivered to-device
   events has been processed.

**Regression test.** Fabric verifies the nio user with no existing DM while a
proxy delays the invite by 3 s; assert the request is sent after the invite
lands and the flow completes. With "verified devices only" enabled, verify nio
and assert the flow completes.

---

## 10. Cross-client interoperability failures

Severity: major (a user whose other devices run another client cannot verify).
Frequency: occasional. Local per client, but systematic without conformance
tests.

**Symptom.** "Verification cancelled" as soon as Fluffychat accepts; Element X
spins forever verifying with SchildiChat; grey shield after verifying on
Conduit; "Unsupported verification method" for QR in matrix-js-sdk.

**Root cause.** Method negotiation and edge cases differ between
implementations; servers deliver to-device events more than once or out of
order ([element-ios#5974](https://github.com/element-hq/element-ios/issues/5974)); SDK APIs expose methods that are not actually
supported ([matrix-js-sdk#5092](https://github.com/matrix-org/matrix-js-sdk/issues/5092)).

**Evidence.** [element-web#17180](https://github.com/element-hq/element-web/issues/17180), [element-x-android#5257](https://github.com/element-hq/element-x-android/issues/5257),
[element-ios#5974](https://github.com/element-hq/element-ios/issues/5974), [matrix-js-sdk#5092](https://github.com/matrix-org/matrix-js-sdk/issues/5092), [element-web#21021](https://github.com/element-hq/element-web/issues/21021),
[element-android#8857](https://github.com/element-hq/element-android/issues/8857), [element-web#29625](https://github.com/element-hq/element-web/issues/29625).

**Design invariant (Fabric).** Fabric advertises exactly the methods it
implements, negotiates the intersection, supports SAS with emoji and decimal,
QR show, scan and reciprocate, tolerates duplicated and reordered to-device
events (mode 4), and is tested against every third-party peer available.

**Regression test.** nio as initiator and as responder, over to-device and
in-room, with emoji and with decimal SAS; a proxy duplicates every
verification event once; all must complete.

---

## 11. Server-side cross-signing quirks the client must survive

Severity: major. Frequency: occasional. Local (client robustness).

**Symptom.** Signature uploads report success but the signature never appears;
devices that reuse a deleted device's ID can never be verified; cross-signing
a user on another server fails with "no MSK found"; QR login fails with 412
`M_CONCURRENT_WRITE`; a device logged in via OIDC never uploads its keys.

**Root cause.** Synapse silently discards a new self-signing signature when one
exists ([synapse#17376](https://github.com/element-hq/synapse/issues/17376)), keeps stale signatures from a previous device with
the same ID, failed over federation ([element-web#12973](https://github.com/element-hq/element-web/issues/12973)), had rendezvous ETag
races behind workers ([synapse#18155](https://github.com/element-hq/synapse/issues/18155)); Element X never called `/keys/upload`
after MSC3861 login ([element-x-android#5811](https://github.com/element-hq/element-x-android/issues/5811)).

**Evidence.** [synapse#17376](https://github.com/element-hq/synapse/issues/17376), [element-web#12973](https://github.com/element-hq/element-web/issues/12973), [element-web#12790](https://github.com/element-hq/element-web/issues/12790),
[element-web#26011](https://github.com/element-hq/element-web/issues/26011), [synapse#18155](https://github.com/element-hq/synapse/issues/18155), [element-x-android#5811](https://github.com/element-hq/element-x-android/issues/5811).

**Design invariant (Fabric).**
1. Every upload that changes trust (device keys, signatures, cross-signing
   keys) is followed by a read-back `/keys/query` that confirms the expected
   state; a mismatch is a typed failure with diagnostics.
2. Fabric never supplies a device ID at login (no reuse); the server allocates
   it.
3. Device keys are uploaded as part of the login state machine on every login
   path (password, OAuth, QR) before the session is considered usable.

**Regression test.** Proxy injects a 200 response to `/keys/signatures/upload`
but strips the signature from the next `/keys/query`; assert Fabric reports
the mismatch and retries. Log in via each supported login path on tuwunel and
assert `/keys/upload` happened before the first `/sync`.

---

## 12. Security properties of verification and key acceptance

Severity: critical. Frequency: rare but high impact. ARCHITECTURAL.

**Symptom / risk.** Two fresh, unverified devices of the same account offered
to cross-sign each other without user input, which could build a rogue trust
circle ([element-web#25720](https://github.com/element-hq/element-web/issues/25720)); in 2016 nothing bound published identity keys to
the Olm sender ([element-web#2215](https://github.com/element-hq/element-web/issues/2215)); an unknown key-share attack on Olm was
reported ([element-web#2483](https://github.com/element-hq/element-web/issues/2483)); room keys were requested from other users even
though forwarded keys from them are rejected ([matrix-js-sdk#2982](https://github.com/matrix-org/matrix-js-sdk/pull/2982)), and
Element X rejected legitimate history keys as unrequested forwards
([element-x-ios#1842](https://github.com/element-hq/element-x-ios/issues/1842)).

**Root cause.** Trust decisions spread across code paths without a single
policy; key acceptance rules implicit.

**Evidence.** [element-web#25720](https://github.com/element-hq/element-web/issues/25720), [element-web#2215](https://github.com/element-hq/element-web/issues/2215), [element-web#2483](https://github.com/element-hq/element-web/issues/2483),
[matrix-js-sdk#2982](https://github.com/matrix-org/matrix-js-sdk/pull/2982), [element-x-ios#1842](https://github.com/element-hq/element-x-ios/issues/1842), [element-meta#2642](https://github.com/element-hq/element-meta/issues/2642).

**Design invariant (Fabric).**
1. SAS MACs cover the exact key IDs and keys exchanged; a key is marked
   verified only if it equals the key the server publishes for that ID.
2. Secrets are sent only to own devices that are cross-signed by the current
   self-signing key, after an explicit request.
3. Forwarded room keys are accepted only from own verified devices in response
   to Fabric's own outstanding requests, and history bundles only from the
   inviter under the history-sharing rules; everything else is dropped and
   logged.
4. An unverified own device cannot verify another own device.

**Regression test.** Python driver crafts SAS flows with a mismatched key ID
and with a key different from the published one: Fabric cancels with
`m.key_mismatch`. The driver (another user) sends an unsolicited
`m.forwarded_room_key`: Fabric ignores it. Two fresh Fabric devices of the same
account: neither can verify the other.

---

## 13. Silent no-op and destructive secondary flows

Severity: major. Frequency: occasional regressions. Local, but needs a rule.

**Symptom.** "Manually verify by text" and "Manually verify all remote
sessions" do nothing; "Encryption upgrade available" deletes all verifications;
the "upgrade encryption" prompt leads nowhere.

**Root cause.** Rarely used paths regressed during rewrites without tests
([element-web#27201](https://github.com/element-hq/element-web/issues/27201), [element-web#25375](https://github.com/element-hq/element-web/issues/25375), [element-web#27613](https://github.com/element-hq/element-web/issues/27613),
[element-web#21370](https://github.com/element-hq/element-web/issues/21370), [element-web#22893](https://github.com/element-hq/element-web/issues/22893), [element-web#27455](https://github.com/element-hq/element-web/issues/27455)).

**Evidence.** [element-web#27201](https://github.com/element-hq/element-web/issues/27201), [element-web#25375](https://github.com/element-hq/element-web/issues/25375), [element-web#27613](https://github.com/element-hq/element-web/issues/27613),
[element-web#21370](https://github.com/element-hq/element-web/issues/21370), [element-web#22893](https://github.com/element-hq/element-web/issues/22893), [element-web#27455](https://github.com/element-hq/element-web/issues/27455).

**Design invariant (Fabric).** Every user-initiated security action ends in a
visible terminal state (success or typed error) within a bounded time, is
covered by a UI test that asserts that terminal state, and never removes
existing trust without an explicit confirmation naming what will be lost.

**Regression test.** A UI test harness drives every security action with
injected failures and asserts a terminal state is shown each time.

---

## 14. Verification UI crashes and dead ends

Severity: minor to major. Frequency: occasional. Local.

**Symptom.** Crashes in QR scanning, in security settings, after verification
on startup; freezes when finishing verification; the verification window
opening behind settings.

**Evidence.** [element-android#4361](https://github.com/element-hq/element-android/issues/4361), [element-android#5295](https://github.com/element-hq/element-android/issues/5295),
[element-android#2774](https://github.com/element-hq/element-android/issues/2774), [element-web#20209](https://github.com/element-hq/element-web/issues/20209), [element-web#15685](https://github.com/element-hq/element-web/issues/15685),
[element-web#27463](https://github.com/element-hq/element-web/issues/27463), [element-web#32459](https://github.com/element-hq/element-web/issues/32459).

**Design invariant (Fabric).** The verification UI handles missing camera,
denied permission and malformed QR payloads, and every verification sheet is
attached to the frontmost relevant window.

**Regression test.** Fuzz the QR payload parser with random bytes and the
spec's examples; run the verification UI with the camera unavailable and with
permission denied.
