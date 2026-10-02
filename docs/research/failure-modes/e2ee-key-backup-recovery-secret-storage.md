# Failure modes: key backup, recovery and secret storage (4S)

Scope: server-side Megolm key backup (`m.megolm_backup.v1.curve25519-aes-sha2`),
secret storage (4S/SSSS: default key, key descriptions, encrypted secrets in
account data), recovery keys and passphrases, key export and import, dehydrated
devices, and the "key storage out of sync" state, across Element's clients,
SDKs and servers. Related files: `e2ee-verification-cross-signing.md` (identity
reset), `e2ee-unable-to-decrypt.md` (history UTDs),
`e2ee-multi-process-and-store-integrity.md` (store performance and loss).

## Overview

Digest match count: 1,300 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 609 | element-x-ios | 39 |
| element-android | 93 | hydrogen-web | 32 |
| element-ios | 84 | riot-android | 21 |
| matrix-js-sdk | 78 | synapse | 21 |
| element-meta | 75 | element-desktop | 18 |
| matrix-rust-sdk | 74 | matrix-ios-sdk | 17 |
| matrix-react-sdk | 67 | matrix-authentication-service | 4 |
| element-x-android | 63 | sliding-sync, vodozemac | 2 each |
| matrix-rust-components-swift | 1 | | |

By year: 2015=1, 2016=2, 2017=1, 2018=18, 2019=135, 2020=334, 2021=131,
2022=89, 2023=134, 2024=177, 2025=198, 2026=80.

What dominates: Element Web, which built the secure-backup and secret-storage
UX first (2018-2020) and rebuilt it twice (cross-signing in 2020, the new
"Encryption" settings and "key storage out of sync" toasts in 2024-2025). The
2019-2020 spike is the launch of online key backup and then 4S with
cross-signing. 2024-2026 growth comes from Element X adopting backup (with
large-account failures), Element Web's Rust migration, and the recovery
redesign. Several of the highest-comment items are flaky end-to-end tests of
recovery flows (for example a test with 404 comments), which is itself a
signal of how stateful and timing-sensitive these flows are.

How it evolved:

- 2017: keys lived only on devices; "we should never delete private keys
  without confirming with the user" ([element-web#3611](https://github.com/element-hq/element-web/issues/3611)); manual export and
  import ([matrix-react-sdk#617](https://github.com/matrix-org/matrix-react-sdk/pull/617)); running out of localStorage storing keys
  ([element-web#3660](https://github.com/element-hq/element-web/issues/3660)).
- 2018-2019: online backup launches; signature trust confusion
  ([element-web#8142](https://github.com/element-hq/element-web/issues/8142), [element-web#9357](https://github.com/element-hq/element-web/issues/9357)); slow backup and restore
  ([element-web#7863](https://github.com/element-hq/element-web/issues/7863), [element-web#9425](https://github.com/element-hq/element-web/issues/9425)); backup broken after password change
  ([element-web#9434](https://github.com/element-hq/element-web/issues/9434)); a recovery-key encoding break from a dependency update
  ([matrix-js-sdk#931](https://github.com/matrix-org/matrix-js-sdk/pull/931)).
- 2020: 4S and cross-signing; resets that desynchronise everything
  ([element-web#13212](https://github.com/element-hq/element-web/issues/13212), [element-web#15230](https://github.com/element-hq/element-web/issues/15230)); wording confusion ("Security
  Key", [element-web#15500](https://github.com/element-hq/element-web/issues/15500)).
- 2021-2023: restore performance on large accounts ([element-web#19778](https://github.com/element-hq/element-web/issues/19778), three
  hours for 124 MB), "connect to backup" failures ([element-web#23497](https://github.com/element-hq/element-web/issues/23497)), Element
  X's first backup on large accounts ([element-x-ios#1976](https://github.com/element-hq/element-x-ios/issues/1976)).
- 2024: Rust migration: app freezes while uploading ([element-web#26488](https://github.com/element-hq/element-web/issues/26488)),
  reset blocking the app for minutes ([element-web#26892](https://github.com/element-hq/element-web/issues/26892)), a fresh login
  creating a new backup ([element-web#26814](https://github.com/element-hq/element-web/issues/26814)), keys from other implementations
  failing to import ([element-meta#2338](https://github.com/element-hq/element-meta/issues/2338), [matrix-rust-sdk#3211](https://github.com/matrix-org/matrix-rust-sdk/issues/3211)).
- 2025-2026: "key storage out of sync" loops ([element-web#29164](https://github.com/element-hq/element-web/issues/29164),
  [element-web#31793](https://github.com/element-hq/element-web/issues/31793)), secrets encrypted with a non-default key
  ([element-web#29553](https://github.com/element-hq/element-web/issues/29553)), recovery keys rejected, history lost after
  verification ([element-web#34829](https://github.com/element-hq/element-web/issues/34829)).

Recurring themes: the account's encryption configuration is a set of
loosely coupled server objects that clients mutate piecemeal; operations on
large key sets are done as single transactions or single requests; backed-up
data from one implementation is rejected wholesale by another; failures are
swallowed.

Failure modes, ordered by severity times frequency:

1. Secret storage and backup configuration drift out of sync
2. Backups are created, replaced or deleted unexpectedly, losing history
3. Backup work blocks or freezes the app on large accounts
4. Restore is all-or-nothing, non-resumable, or on-demand only
5. Keys from other implementations fail to import, and one bad key fails the batch
6. Backup trust evaluation fails, silently disabling backup
7. Keys never reach the backup
8. Recovery keys and passphrases are rejected, or prompts loop
9. Recovery and backup operations fail silently
10. Megolm key merge and provenance rules are wrong
11. Dehydrated devices break other flows
12. Logout, password change and key loss
13. Manual key export and import fail on real data

---

## 1. Secret storage and backup configuration drift out of sync

Severity: critical (accounts unable to verify, restore or reset; history loss).
Frequency: frequent 2020-2026. ARCHITECTURAL (account crypto configuration as
a single aggregate).

**Symptom.** Entering the correct passphrase verifies the session but a second
passphrase prompt appears for the backup; "Verify with recovery key" does
nothing; "Your key storage is out of sync" appears on every launch and does
not go away after entering the recovery key, or the app offers to create a
new recovery key instead; after another client turns key storage off and on,
Element Web lets the user change the recovery key without having the backup
key, and the new key no longer unlocks the backup.

**Root cause.** The configuration is spread across independent objects:
`m.secret_storage.default_key`, one or more `m.secret_storage.key.<id>`
descriptions, secrets (`m.cross_signing.*`, `m.megolm_backup.v1`) each
encrypted under some key ID, the backup version and its `auth_data`, and the
published cross-signing keys. Clients changed subsets:

- "Reset" under Secure Backup created a new 4S key and made it default without
  re-encrypting the cross-signing secrets ([element-web#22727](https://github.com/element-hq/element-web/issues/22727)); on an
  unverified device it created 4S with no cross-signing keys at all
  ([element-web#27806](https://github.com/element-hq/element-web/issues/27806), "Please break everything about my encryption",
  [element-meta#2595](https://github.com/element-hq/element-meta/issues/2595)); it deleted the existing backup without checking that 4S
  already worked or that all keys had been downloaded ([element-web#27841](https://github.com/element-hq/element-web/issues/27841)).
- Secrets encrypted with a non-default key made the verification dialog a
  silent no-op ("Request for non-default 4S key", [element-web#29553](https://github.com/element-hq/element-web/issues/29553));
  4S lacking cross-signing keys made recovery-key verification do nothing
  ([element-web#27808](https://github.com/element-hq/element-web/issues/27808)).
- The "out of sync" detector was computed differently from the repair path, so
  toasts persisted or reappeared ([element-web#29164](https://github.com/element-hq/element-web/issues/29164), [element-web#30334](https://github.com/element-hq/element-web/issues/30334),
  [element-web#30894](https://github.com/element-hq/element-web/issues/30894), [element-web#31494](https://github.com/element-hq/element-web/issues/31494), [element-web#29110](https://github.com/element-hq/element-web/issues/29110),
  [element-x-ios#3889](https://github.com/element-hq/element-x-ios/issues/3889)), offered the wrong repair ([element-web#31793](https://github.com/element-hq/element-web/issues/31793)), or
  missed real desync after another client's changes ([element-web#29170](https://github.com/element-hq/element-web/issues/29170)).
- "Reset everything" did not reset the backup ([element-web#26717](https://github.com/element-hq/element-web/issues/26717)); resetting
  cross-signing did not reset the 4S password ([element-web#13212](https://github.com/element-hq/element-web/issues/13212)).

**Triggers.** Resets from settings, multiple clients editing the same account,
devices without the private keys performing resets, partial failures mid-reset.

**Affected.** Element Web/Desktop 2020-2026, Element X iOS, Element Android
(behaving differently from Web, [element-web#27841](https://github.com/element-hq/element-web/issues/27841)).

**Fix history and recurrence.** Buttons removed, detectors tuned, flows
rewritten in 2024-2025; new variants still reported in 2026.

**Evidence.** [element-web#22727](https://github.com/element-hq/element-web/issues/22727), [element-web#27806](https://github.com/element-hq/element-web/issues/27806), [element-web#27841](https://github.com/element-hq/element-web/issues/27841),
[element-web#29553](https://github.com/element-hq/element-web/issues/29553), [element-web#27808](https://github.com/element-hq/element-web/issues/27808), [element-web#29164](https://github.com/element-hq/element-web/issues/29164),
[element-web#31793](https://github.com/element-hq/element-web/issues/31793), [element-web#29170](https://github.com/element-hq/element-web/issues/29170), [element-web#30334](https://github.com/element-hq/element-web/issues/30334),
[element-web#31494](https://github.com/element-hq/element-web/issues/31494), [element-x-ios#3889](https://github.com/element-hq/element-x-ios/issues/3889), [element-web#26717](https://github.com/element-hq/element-web/issues/26717),
[element-web#13212](https://github.com/element-hq/element-web/issues/13212), [element-meta#2595](https://github.com/element-hq/element-meta/issues/2595).

**Design invariant (Fabric).**
1. The account's encryption configuration is one typed aggregate
   (`AccountCryptoConfiguration`) assembled from account data, the backup
   version and the own `/keys/query` result, and evaluated by one pure
   function into a verdict enum: `consistent`, `noSecretStorage`,
   `secretEncryptedWithNonDefaultKey(secret, key)`,
   `crossSigningMissingFromSecretStorage`, `backupKeyMissing`,
   `backupKeyMismatchesBackupVersion`, `publicKeysNotPublished`,
   `privateKeysMismatchPublished`.
2. The "out of sync" UI is a projection of that verdict, and each verdict has
   exactly one repair action; after any repair the verdict is recomputed by
   the same function.
3. Fabric never changes the default key without first re-encrypting every
   secret it holds under the new key, never writes 4S lacking cross-signing
   secrets, and never deletes a backup that it can still use.
4. Multi-object changes go through the journaled identity state machine
   described in the verification file (mode 2).

**Regression test.** A Python driver (vodozemac primitives plus 4S AES-HMAC
from the spec) puts a tuwunel account into each inconsistent configuration
listed above. For each, Fabric logs in, reports the expected verdict, applies
the repair, and an independent Python checker confirms the result is
consistent (default key decrypts every secret, backup key matches the backup
version's public key, private cross-signing keys match the published ones).

---

## 2. Backups are created, replaced or deleted unexpectedly, losing history

Severity: critical (irreversible history loss). Frequency: occasional, with
release-blocker regressions. ARCHITECTURAL (who may create backup versions).

**Symptom.** A fresh login, verified with the passphrase, created a brand-new
key backup; if no other session was online, all history was lost. Other paths:
after deleting a backup the client still reported it; resetting recovery
replaced the backup while most keys had never been downloaded locally; keys
held only in a legacy store were never put in the new backup.

**Root cause.** Backup version creation was reachable from login,
verification and reset paths, and the client's cached backup state diverged
from the server's: [element-web#26814](https://github.com/element-hq/element-web/issues/26814) (release blocker, 2024);
`getServerBackupInfo()` returned a deleted backup ([matrix-js-sdk#4534](https://github.com/matrix-org/matrix-js-sdk/issues/4534));
resets created new versions without checking ([element-web#27841](https://github.com/element-hq/element-web/issues/27841)); clients
only download keys on demand since 2023, so a reset uploads only the subset a
device happens to hold ([element-meta#2446](https://github.com/element-hq/element-meta/issues/2446)); keys not migrated from the
legacy Android store were missing after a reset ([element-android#8814](https://github.com/element-hq/element-android/issues/8814)).

**Evidence.** [element-web#26814](https://github.com/element-hq/element-web/issues/26814), [matrix-js-sdk#4534](https://github.com/matrix-org/matrix-js-sdk/issues/4534), [element-web#27841](https://github.com/element-hq/element-web/issues/27841),
[element-meta#2446](https://github.com/element-hq/element-meta/issues/2446), [element-android#8814](https://github.com/element-hq/element-android/issues/8814), [element-web#26717](https://github.com/element-hq/element-web/issues/26717).

**Design invariant (Fabric).**
1. A new backup version is created only by an explicit user action (set up or
   reset key storage), only after `GET /room_keys/version` has confirmed the
   current server state in the same operation, and never from login or
   verification.
2. Before any reset that replaces a usable backup, Fabric completes a full
   download of the current backup (mode 4) or shows how many keys would be
   lost and requires explicit confirmation.
3. `M_WRONG_ROOM_KEYS_VERSION` on upload means "re-read server state", never
   "create a version".
4. Cached backup state is replaced atomically on any create or delete.

**Regression test.** Two Fabric devices enable backup at the same moment
(scripted): exactly one version exists afterwards and both use it. Fresh
login verified via recovery key: assert no `POST /room_keys/version`. Proxy
returns `M_WRONG_ROOM_KEYS_VERSION` once: assert Fabric re-reads and does not
create a version. Reset with 1,000 keys on the server and 10 locally: assert
the full download runs (or the confirmation names 990 keys) before deletion.

---

## 3. Backup work blocks or freezes the app on large accounts

Severity: critical (performance; messages take minutes to send). Frequency:
frequent for heavy users. ARCHITECTURAL (data model for backup state,
transaction sizing).

**Symptom.** Element Web freezes for about 10 s every 2-5 s while uploading
keys; after a reset, typed messages are not sent for several minutes; after
importing 420,000 keys messages take five minutes to send; importing a 300 MB
export never finishes and then crashes with an out-of-memory error on every
launch; export fails on big databases; restoring 124 MB of keys takes three
hours; the same 100 keys are re-uploaded over and over.

**Root cause.**
- Backup state stored as a per-session boolean (`needs_backup`), so a reset or
  version change rewrote every row in one huge write transaction that locked
  the session store and, through the Rust `save_changes_lock`, blocked sync
  and sending; interrupted by a refresh, the transaction was not retried
  ([element-web#26892](https://github.com/element-hq/element-web/issues/26892)). Rust rows were about five times bigger than legacy
  rows, so this got slower.
- Upload batches computed on the UI thread in WASM ([element-web#26488](https://github.com/element-hq/element-web/issues/26488)); the
  "backed up" mark not committed, so the same batch was re-uploaded
  ([element-web#26782](https://github.com/element-hq/element-web/issues/26782)).
- Import logged the entire map of imported room keys in one log line and held
  everything in memory ([element-desktop#1394](https://github.com/element-hq/element-desktop/issues/1394)); export read all sessions in a
  single transaction ([matrix-rust-sdk#2914](https://github.com/matrix-org/matrix-rust-sdk/issues/2914)).
- Legacy restore wrote keys individually ([element-web#19778](https://github.com/element-hq/element-web/issues/19778)); no progress or
  cancellation ([element-web#7863](https://github.com/element-hq/element-web/issues/7863), [element-web#9425](https://github.com/element-hq/element-web/issues/9425), [element-web#17950](https://github.com/element-hq/element-web/issues/17950)).
- Element X enabling backup on a 328 MB backup failed repeatedly and confused
  other clients ([element-x-ios#1976](https://github.com/element-hq/element-x-ios/issues/1976)).

**Affected.** Element Web/Desktop 2018-2024, Element X iOS 2023, Element Android
([element-android#2262](https://github.com/element-hq/element-android/issues/2262), crash while backing up).

**Evidence.** [element-web#26892](https://github.com/element-hq/element-web/issues/26892), [element-web#26488](https://github.com/element-hq/element-web/issues/26488), [element-web#26782](https://github.com/element-hq/element-web/issues/26782),
[element-web#26783](https://github.com/element-hq/element-web/issues/26783), [element-desktop#1394](https://github.com/element-hq/element-desktop/issues/1394), [matrix-rust-sdk#2914](https://github.com/matrix-org/matrix-rust-sdk/issues/2914),
[element-web#19778](https://github.com/element-hq/element-web/issues/19778), [element-web#7863](https://github.com/element-hq/element-web/issues/7863), [element-web#9425](https://github.com/element-hq/element-web/issues/9425),
[element-web#17950](https://github.com/element-hq/element-web/issues/17950), [element-x-ios#1976](https://github.com/element-hq/element-x-ios/issues/1976), [element-web#8047](https://github.com/element-hq/element-web/issues/8047),
[element-android#2262](https://github.com/element-hq/element-android/issues/2262).

**Design invariant (Fabric).**
1. Each inbound session row stores `backedUpInVersion: BackupVersion?`; a
   session needs upload when that differs from the current version. Changing
   or resetting the version is an O(1) metadata write; no bulk row rewrite
   exists anywhere.
2. Uploads, downloads, imports and exports run as background jobs in bounded
   chunks (each transaction under a time budget, for example 10 ms), never
   holding the writer across network I/O, with persisted progress and
   cancellation.
3. Backup jobs never block sync or sending: the send path has priority on the
   writer.
4. Logging never includes unbounded collections; counts and IDs only.
5. Memory for import and export is bounded and streaming.

**Regression test.** Benchmark (release build) with 400,000 inbound sessions:
reset backup completes its local part in under 100 ms; while the 400,000
sessions upload to tuwunel, sending a message in an encrypted room keeps p95
send latency within the normal budget; importing a 300 MB export keeps RSS
under a fixed ceiling and completes; killing Fabric at 50% of an upload and
relaunching resumes without re-uploading committed batches.

---

## 4. Restore is all-or-nothing, non-resumable, or on-demand only

Severity: major (history unreadable on new devices; latent loss on reset).
Frequency: frequent. ARCHITECTURAL (restore as a durable job).

**Symptom.** After verifying a new session, history stays UTD for minutes or
forever; restore must be triggered by hand and asks for the key again; the
restore modal can be dismissed mid-way; after verification, all old history is
UTD on every session; a key that is present locally but ratcheted too far is
never fetched again from backup.

**Root cause.** Full restore after verification took tens of minutes on large
backups and could not resume after the app was suspended or killed, so
clients switched to fetching keys on demand per UTD ([element-meta#757](https://github.com/element-hq/element-meta/issues/757),
[element-meta#2446](https://github.com/element-hq/element-meta/issues/2446)); the device then never holds a full copy, which makes
resets lossy (mode 2). Restore was not triggered after login or verification
([element-web#23931](https://github.com/element-hq/element-web/issues/23931), [element-web#27009](https://github.com/element-hq/element-web/issues/27009), [element-web#29994](https://github.com/element-hq/element-web/issues/29994),
[element-web#34829](https://github.com/element-hq/element-web/issues/34829)); a key with first known index 11 blocked fetching the
index-0 copy ([matrix-rust-sdk#3446](https://github.com/matrix-org/matrix-rust-sdk/issues/3446)); the existing backup was not
re-checked when trying to fix UTDs ([element-web#20461](https://github.com/element-hq/element-web/issues/20461)).

**Evidence.** [element-meta#757](https://github.com/element-hq/element-meta/issues/757), [element-meta#2446](https://github.com/element-hq/element-meta/issues/2446), [element-web#23931](https://github.com/element-hq/element-web/issues/23931),
[element-web#27009](https://github.com/element-hq/element-web/issues/27009), [element-web#29994](https://github.com/element-hq/element-web/issues/29994), [element-web#34829](https://github.com/element-hq/element-web/issues/34829),
[matrix-rust-sdk#3446](https://github.com/matrix-org/matrix-rust-sdk/issues/3446), [element-web#20461](https://github.com/element-hq/element-web/issues/20461), [element-web#10577](https://github.com/element-hq/element-web/issues/10577),
[element-web#17950](https://github.com/element-hq/element-web/issues/17950).

**Design invariant (Fabric).**
1. As soon as a device holds a trusted backup key, it schedules a durable,
   resumable background full download (newest rooms first, paged), with
   progress persisted per page and shown in settings.
2. On-demand fetches for visible UTDs preempt the background job, including
   when the local copy is ratcheted past the needed index.
3. Restore is triggered automatically on every path that yields the backup key
   (recovery key entry, secret sharing after verification, 4S unlock).

**Regression test.** Seed a tuwunel backup with 20,000 sessions across 200
rooms; log in a new Fabric device and verify via recovery key; kill it at about
50% of the download; relaunch; assert the download resumes from its checkpoint,
completes, and every seeded event decrypts. Ratchet variant: give the new
device a session at index 11 via a direct `m.room_key`, with index 0 in the
backup; assert messages 0-10 decrypt after an on-demand fetch.

---

## 5. Keys from other implementations fail to import, and one bad key fails the batch

Severity: major (history UTDs despite a correct backup). Frequency:
occasional, persistent. ARCHITECTURAL (decoding policy and fault isolation).

**Symptom.** "Successfully imported room keys total_count=0" after a
successful download; errors such as `InvalidPadding(UnpadError)`, "missing
field `sender_claimed_keys`", "expected an array of length 32",
`OLM.BAD_MESSAGE_MAC`; a downgrade leaving 4,650 of 5,705 keys undecryptable;
"bad MAC for the secret `m.cross_signing.master`".

**Root cause.** Different implementations disagree on what is valid. libolm
accepted malformed PKCS#7 padding, so clients built on it uploaded keys that
vodozemac correctly rejects ([element-meta#2338](https://github.com/element-hq/element-meta/issues/2338)); Ruma required
`sender_claimed_keys`, which some clients omitted, and the failure surfaced as
zero keys imported ([matrix-rust-sdk#3211](https://github.com/matrix-org/matrix-rust-sdk/issues/3211), [matrix-rust-sdk#3197](https://github.com/matrix-org/matrix-rust-sdk/issues/3197));
`forwarding_curve25519_key_chain` came as strings rather than byte arrays
([matrix-rust-sdk#3247](https://github.com/matrix-org/matrix-rust-sdk/issues/3247)); decryption failures of backed-up keys were not shown
at all ([matrix-rust-sdk#3875](https://github.com/matrix-org/matrix-rust-sdk/issues/3875), partly caused by a Fluffychat bug). Epic:
[element-meta#2350](https://github.com/element-hq/element-meta/issues/2350).

**Evidence.** [element-meta#2338](https://github.com/element-hq/element-meta/issues/2338), [matrix-rust-sdk#3211](https://github.com/matrix-org/matrix-rust-sdk/issues/3211),
[matrix-rust-sdk#3197](https://github.com/matrix-org/matrix-rust-sdk/issues/3197), [matrix-rust-sdk#3247](https://github.com/matrix-org/matrix-rust-sdk/issues/3247), [matrix-rust-sdk#3875](https://github.com/matrix-org/matrix-rust-sdk/issues/3875),
[element-meta#2350](https://github.com/element-hq/element-meta/issues/2350), [matrix-js-sdk#3140](https://github.com/matrix-org/matrix-js-sdk/issues/3140), [element-web#29774](https://github.com/element-hq/element-web/issues/29774),
[element-web#34878](https://github.com/element-hq/element-web/issues/34878).

**Design invariant (Fabric).**
1. Each backed-up session is decrypted, decoded and validated independently;
   the outcome per session is an enum (`imported`, `skippedWorseCopy`,
   `failed(reason)`) and the import result reports counts per reason.
2. Decoding is lenient for spec-optional or commonly mis-encoded
   non-security fields (`sender_claimed_keys` optional, both encodings of the
   forwarding chain) and strict for security properties (MAC, padding,
   key lengths), exactly matching vodozemac's decisions.
3. Per-session failures are surfaced on the affected UTDs ("key found in
   backup but corrupt") instead of "waiting for this message".

**Regression test.** Using vodozemac's `PkEncryption` in Python, build a
backup with 100 sessions in which three are malformed (bad padding, missing
`sender_claimed_keys`, string-encoded forwarding chain); Fabric imports 97,
accepts or rejects the other three exactly as vodozemac does, and shows a
reason on the affected events. Fabric's own uploads must be decryptable by
vodozemac's `PkDecryption`.

---

## 6. Backup trust evaluation fails, silently disabling backup

Severity: major. Frequency: occasional, recurring 2019-2025. ARCHITECTURAL
(trust rules).

**Symptom.** "Backup is not signed by any of your devices" when it is; "invalid
signature from verified device"; "signature from unknown device" after
removing devices; backup claims to be disabled; uploads stall forever because
the backup has only signatures from logged-out devices; "Allow key storage"
and re-enabling backups fail silently when the server backup is untrusted.

**Root cause.** Trust was computed from device signatures only, did not treat
signatures from deleted devices as merely unknown, and ignored the spec's
alternative (the public key matches a private key obtained from a trusted
source): [element-web#8142](https://github.com/element-hq/element-web/issues/8142), [element-web#9357](https://github.com/element-hq/element-web/issues/9357), [element-meta#1606](https://github.com/element-hq/element-meta/issues/1606),
[element-web#8213](https://github.com/element-hq/element-web/issues/8213), [element-web#11404](https://github.com/element-hq/element-web/issues/11404), [matrix-js-sdk#4676](https://github.com/matrix-org/matrix-js-sdk/issues/4676); type confusion
in `is_verified` broke uploads ([element-web#12693](https://github.com/element-hq/element-web/issues/12693), [element-web#12901](https://github.com/element-hq/element-web/issues/12901));
backups not signed by the master key caused UTDs on new devices
([element-meta#2595](https://github.com/element-hq/element-meta/issues/2595)); trust failures were not surfaced ([element-web#29856](https://github.com/element-hq/element-web/issues/29856),
[element-web#30706](https://github.com/element-hq/element-web/issues/30706)).

**Evidence.** [element-web#8142](https://github.com/element-hq/element-web/issues/8142), [element-web#9357](https://github.com/element-hq/element-web/issues/9357), [element-meta#1606](https://github.com/element-hq/element-meta/issues/1606),
[element-web#8213](https://github.com/element-hq/element-web/issues/8213), [element-web#11404](https://github.com/element-hq/element-web/issues/11404), [matrix-js-sdk#4676](https://github.com/matrix-org/matrix-js-sdk/issues/4676),
[element-web#12693](https://github.com/element-hq/element-web/issues/12693), [element-web#12901](https://github.com/element-hq/element-web/issues/12901), [element-meta#2595](https://github.com/element-hq/element-meta/issues/2595),
[element-web#29856](https://github.com/element-hq/element-web/issues/29856), [element-web#30706](https://github.com/element-hq/element-web/issues/30706).

**Design invariant (Fabric).**
1. A backup version is trusted if and only if it carries a valid signature
   from the trusted master key or a verified own device, or its public key
   matches a backup private key Fabric obtained from a trusted source (user
   entry, 4S, secret sharing from a verified own device). Signatures from
   unknown or deleted devices are ignored, not "invalid".
2. When Fabric trusts a backup by key match, it adds its own master-key
   signature (if it holds the key) so other devices trust it too.
3. An untrusted backup is a visible verdict (mode 1) with a repair action;
   uploads never stall silently.

**Regression test.** With the Python driver, create backups that are (a)
signed only by a deleted device, (b) signed only by the master key, (c)
unsigned with the private key stored in 4S; Fabric must use (b) and (c), add a
master-key signature to (c), and present (a) as untrusted with a repair option
that uses the recovery key.

---

## 7. Keys never reach the backup

Severity: major. Frequency: occasional. Partly ARCHITECTURAL.

**Symptom.** A new device restores the backup and finds history missing:
keys were never uploaded because a client did not enable backup automatically,
because they lived in a legacy store, because uploading "failed silently", or
because no device holding them was online.

**Evidence.** [element-meta#2596](https://github.com/element-hq/element-meta/issues/2596), [element-android#8814](https://github.com/element-hq/element-android/issues/8814),
[element-meta#2421](https://github.com/element-hq/element-meta/issues/2421), [element-web#24592](https://github.com/element-hq/element-web/issues/24592), [element-web#26530](https://github.com/element-hq/element-web/issues/26530),
[element-web#25959](https://github.com/element-hq/element-web/issues/25959), [element-web#23497](https://github.com/element-hq/element-web/issues/23497).

**Root cause.** Upload depended on the backup being "connected" on that device
(manual step on some clients), on keys being in the current store, and on
error-free requests with no visible queue.

**Design invariant (Fabric).**
1. Every inbound session Fabric stores (received directly, forwarded, imported,
   migrated, or received by the agent) is eligible for upload whenever its
   `backedUpInVersion` differs from the current version.
2. Backup is enabled automatically whenever the device holds a trusted backup
   key.
3. The pending-upload count is observable in settings and logs; upload errors
   back off and surface after a threshold.

**Regression test.** nio sends 100 messages across 10 rooms to Fabric (half
while only the agent runs); assert tuwunel's backup contains all 100 sessions
within the budget, verified by downloading and decrypting them with
vodozemac in Python.

---

## 8. Recovery keys and passphrases are rejected, or prompts loop

Severity: major (users locked out, pushed to reset). Frequency: occasional,
recurring. Partly ARCHITECTURAL (validation against loaded state).

**Symptom.** The correct recovery key is rejected after an update; a valid
security key shown as invalid at login, accepted later from another dialog;
passphrase dialogs that cannot be exited; the recovery key demanded on every
boot; "the recovery key you entered is not correct".

**Root cause.** Validation ran before the account data it validates against
was loaded or against the wrong key description ([element-web#27546](https://github.com/element-hq/element-web/issues/27546),
[element-web#18977](https://github.com/element-hq/element-web/issues/18977)); UI state observers did not refresh after success
([element-x-android#2098](https://github.com/element-hq/element-x-android/issues/2098), 32 comments); a dependency change broke recovery-key
encoding ([matrix-js-sdk#931](https://github.com/matrix-org/matrix-js-sdk/pull/931)); flows re-prompted in loops
([element-web#22416](https://github.com/element-hq/element-web/issues/22416), [element-web#32510](https://github.com/element-hq/element-web/issues/32510)); restore with a passphrase was
broken on Element Android ([element-android#526](https://github.com/element-hq/element-android/issues/526)).

**Evidence.** [element-x-android#2098](https://github.com/element-hq/element-x-android/issues/2098), [element-web#28958](https://github.com/element-hq/element-web/issues/28958),
[element-web#30145](https://github.com/element-hq/element-web/issues/30145), [element-web#33718](https://github.com/element-hq/element-web/issues/33718), [element-android#526](https://github.com/element-hq/element-android/issues/526),
[element-web#18977](https://github.com/element-hq/element-web/issues/18977), [element-web#27546](https://github.com/element-hq/element-web/issues/27546), [element-web#22416](https://github.com/element-hq/element-web/issues/22416),
[matrix-js-sdk#931](https://github.com/matrix-org/matrix-js-sdk/pull/931), [element-web#32472](https://github.com/element-hq/element-web/issues/32472), [element-web#30089](https://github.com/element-hq/element-web/issues/30089),
[element-web#32510](https://github.com/element-hq/element-web/issues/32510).

**Design invariant (Fabric).**
1. A recovery key or passphrase is validated against the specific key
   description it should unlock (MAC check for that key ID) only after the
   account data is loaded; the result is an enum (`valid`,
   `wrongKey`, `validButSecretsUseOtherKey(keyId)`, `malformed`).
2. Recovery-key encoding and decoding (base58, `0x8B01` prefix, parity byte,
   whitespace normalisation) and passphrase derivation (PBKDF2 with the stored
   salt and iterations) are tested against spec examples and against
   independently generated keys.

**Regression test.** Unit: spec vectors and 1,000 random keys round-trip; keys
pasted with spaces, newlines and lower case are accepted. Integration: a
Python-generated 4S key with a 500,000-iteration passphrase unlocks Fabric; a
wrong key yields `wrongKey`; secrets encrypted under a non-default key yield
`validButSecretsUseOtherKey`. A proxy delays account data by 5 s at login;
assert validation waits instead of rejecting.

---

## 9. Recovery and backup operations fail silently

Severity: major. Frequency: frequent. ARCHITECTURAL (error surface).

**Symptom.** "Connect to backup" does nothing; "Allow key storage" fails with no
message; a passphrase silently fails during recovery setup; backup download
setup fails silently when the decryption key is missing; spinners that never
end.

**Evidence.** [element-web#24592](https://github.com/element-hq/element-web/issues/24592), [element-web#26530](https://github.com/element-hq/element-web/issues/26530), [element-web#29856](https://github.com/element-hq/element-web/issues/29856),
[element-web#29872](https://github.com/element-hq/element-web/issues/29872), [element-web#29099](https://github.com/element-hq/element-web/issues/29099), [element-web#30706](https://github.com/element-hq/element-web/issues/30706),
[element-web#26413](https://github.com/element-hq/element-web/issues/26413), [element-web#34642](https://github.com/element-hq/element-web/issues/34642).

**Root cause.** Fire-and-forget promises in UI code; errors logged only; no
timeouts.

**Design invariant (Fabric).** Every recovery and backup operation returns a
typed result that the UI must handle (exhaustive `switch` on the result enum);
every operation has a timeout and cancellation; there is no fire-and-forget
async call in these flows.

**Regression test.** Proxy injects, one at a time, 500 on `GET
/room_keys/version`, 403 on account-data `PUT`, a hang on `PUT
/room_keys/keys`; for each, the corresponding UI flow shows a typed error
within the timeout and leaves state consistent.

---

## 10. Megolm key merge and provenance rules are wrong

Severity: major (lost decryptability or permanent warnings). Frequency:
occasional. ARCHITECTURAL (session store semantics).

**Symptom.** Messages decrypted with keys from backup keep a grey shield even
after the sender's direct key arrives; a better (lower-index) key from backup
is ignored because a worse one is stored; a forwarded copy replaces a direct
one and adds warnings.

**Root cause.** "One session per ID" with naive replace rules: Hydrogen kept
an index-3 key when the backup had index 0 ([hydrogen-web#116](https://github.com/element-hq/hydrogen-web/issues/116)); Element R
replaced direct sessions with backed-up ones, adding grey shields
([element-web#26526](https://github.com/element-hq/element-web/issues/26526)); the Rust SDK lacked proper merging until 2025
([matrix-rust-sdk#3703](https://github.com/matrix-org/matrix-rust-sdk/issues/3703)); a too-ratcheted local key blocked fetching a better
one ([matrix-rust-sdk#3446](https://github.com/matrix-org/matrix-rust-sdk/issues/3446)). Backed-up keys are inherently unauthenticated
until MSC4048 ([element-web#14323](https://github.com/element-hq/element-web/issues/14323)).

**Evidence.** [hydrogen-web#116](https://github.com/element-hq/hydrogen-web/issues/116), [element-web#26526](https://github.com/element-hq/element-web/issues/26526),
[matrix-rust-sdk#3703](https://github.com/matrix-org/matrix-rust-sdk/issues/3703), [matrix-rust-sdk#3446](https://github.com/matrix-org/matrix-rust-sdk/issues/3446), [element-web#14323](https://github.com/element-hq/element-web/issues/14323),
[element-web#14506](https://github.com/element-hq/element-web/issues/14506).

**Design invariant (Fabric).**
1. Inbound sessions merge by session ID: decryption capability takes the copy
   with the lowest first known index; provenance (`direct`,
   `forwardedFromOwnVerifiedDevice`, `backup`, `import`) is tracked separately
   and upgraded to `direct` when a directly received key is shown to connect
   (same session, ratchet consistent at its index).
2. A worse copy never replaces a better one.

**Regression test.** Fabric receives session S at index 0 from backup, then the
direct `m.room_key` for S at index 3: messages 0-2 decrypt and all messages
show authenticated after the connection check. Reverse order: same end state.
Then import an export containing S at index 5: nothing changes.

---

## 11. Dehydrated devices break other flows

Severity: major for users who enable it. Frequency: occasional. Local, but must
sit inside the identity state machine.

**Symptom.** With device dehydration enabled, resetting the passphrase fails
("Device dehydration requires cross-signing and secret storage"); a valid key
is rejected at login and the device never rehydrates; a null-pointer crash in
sync; messages still lost while offline; users cannot see their dehydrated
device.

**Evidence.** [element-web#28032](https://github.com/element-hq/element-web/issues/28032), [element-web#27546](https://github.com/element-hq/element-web/issues/27546), [element-web#18977](https://github.com/element-hq/element-web/issues/18977),
[element-web#18541](https://github.com/element-hq/element-web/issues/18541), [element-web#27680](https://github.com/element-hq/element-web/issues/27680), [matrix-js-sdk#5187](https://github.com/matrix-org/matrix-js-sdk/issues/5187),
[matrix-rust-sdk#6910](https://github.com/matrix-org/matrix-rust-sdk/pull/6910), [element-web#29264](https://github.com/element-hq/element-web/issues/29264).

**Design invariant (Fabric).** Dehydrated-device creation, rehydration,
rotation and deletion are steps of the identity state machine (verification
file, mode 2); their failure never blocks identity reset or login, and
rehydration prompts only after the key description is loaded.

**Regression test.** If tuwunel supports MSC3814: reset identity with a
dehydrated device present; assert the reset completes and a new dehydrated
device exists. Otherwise mark as pending server support and unit-test the
state machine with a mocked server.

---

## 12. Logout, password change and key loss

Severity: major. Frequency: occasional. Partly ARCHITECTURAL.

**Symptom.** History gone after logging out without a backup; online backup
breaks after changing the password; password reset prompting to back up keys,
which is impossible; logout stuck on the key backup dialog.

**Evidence.** [element-web#3611](https://github.com/element-hq/element-web/issues/3611), [element-web#9434](https://github.com/element-hq/element-web/issues/9434), [element-web#23698](https://github.com/element-hq/element-web/issues/23698),
[element-web#6681](https://github.com/element-hq/element-web/issues/6681), [riot-android#869](https://github.com/element-hq/riot-android/issues/869), [element-web#19535](https://github.com/element-hq/element-web/issues/19535).

**Design invariant (Fabric).**
1. Logout computes "keys at risk" (sessions with `backedUpInVersion` not
   current) and requires explicit confirmation or completion of the upload
   before wiping.
2. Backup and 4S keys are independent of the account password; password
   changes never touch them.

**Regression test.** With 50 sessions not yet uploaded (proxy blocks
`/room_keys/keys`), logout shows the at-risk count and waits; change password
on tuwunel; assert backup still decrypts afterwards.

---

## 13. Manual key export and import fail on real data

Severity: minor to major. Frequency: occasional. Local.

**Symptom.** Export fails on big databases or with "Permission denied";
importing keys did not decrypt history; export and import desynchronised
sessions between clients.

**Evidence.** [matrix-rust-sdk#2914](https://github.com/matrix-org/matrix-rust-sdk/issues/2914), [element-web#9459](https://github.com/element-hq/element-web/issues/9459), [element-web#9450](https://github.com/element-hq/element-web/issues/9450),
[element-web#8944](https://github.com/element-hq/element-web/issues/8944), [element-meta#1287](https://github.com/element-hq/element-meta/issues/1287).

**Design invariant (Fabric).** Export and import stream session by session with
bounded memory, use the spec's export format (checked against other
implementations), and import through the same merge rules as mode 10.

**Regression test.** Export 100,000 sessions from Fabric, import into a fresh
Fabric device and into a nio client; sample-decrypt events on both.
