# Fabric architecture 30: e2ee and identity

Status: subsystem design for review. Owner: e2ee-and-identity (EI). Builds on
`00-backbone.md` (binding) and adds detail inside its contracts. Where this
design needs a backbone change it says so in section 6 (issues found) and
section 7 (changes requested); it never diverges silently.

Inputs: `docs/REQUIREMENTS.md`; `docs/research/FAILURE-MODES.md` (Laws 1 to
24, C1 to C106); the domain reports `e2ee-unable-to-decrypt`,
`e2ee-verification-cross-signing`, `e2ee-key-backup-recovery-secret-storage`,
`e2ee-multi-process-and-store-integrity`, `security-privacy`,
`auth-session-login-logout-tokens`; Matrix v1.19 in `.tools/matrix-spec`
(`content/client-server-api/modules/end_to_end_encryption.md`, `secrets.md`,
`send_to_device.md`, `device_management.md`, `sso_login.md`, the
authentication sections of `_index.md`, `content/olm-megolm/*`, the
appendices); tuwunel 1.9.3 source; matrix-nio 0.26 and vodozemac 0.10 in
`.tools/venv`; experiments run for this document under
`.tools/experiments/e2ee/`. The v1 archive was mined for facts only. Nothing
here starts from how Element, matrix-rust-sdk or matrix-js-sdk work; where
their fixes are cited it is as evidence of what did not hold.

Scope: FabricCrypto, FabricE2EE, FabricAccount, FabricProtocol/`Crypto/`
(backbone 1.1). That is Olm, Megolm, device and one-time keys, device lists,
key distribution, to-device durability, decryption and the undecryptable
index, key requests, forwarding and withheld, cross-signing, SAS and QR
verification, secret storage, key backup, encrypted attachments, encrypted
history sharing, key export, identity operations, room encryption decisions
on the send path, the Keychain, credentials, login, logout, the account
registry, store identity binding and anti-rollback.

Contents

0. Facts verified for this document
1. Design
2. Failure-mode defenses
3. Spec coverage
4. Test strategy
5. Interfaces with other subsystems
6. Backbone issues
7. Backbone changes requested
Appendix. Superseded facts

---

## 0. Facts verified for this document

Experiments live in `.tools/experiments/e2ee/` (throwaway, not project
source). Keychain probes used a dedicated keychain file outside the search
list; the user's login keychain was never written, and the search list was
restored and checked.

| # | Fact | How verified | Consequence |
|---|------|--------------|-------------|
| K2 | For file-based keychain items neither `kSecUseAuthenticationUIFail` nor `LAContext.interactionNotAllowed` suppresses the ACL confirmation dialog: `SecItemCopyMatching` blocks the calling thread until the user answers. | `kc readla`, `kc read` with `timeout` | Every Keychain call runs on a dedicated thread with a deadline; a deadline miss is `unavailable(.interactionRequired)`, never `absent` (1.6). |
| K3 | Only the deprecated `SecKeychainSetUserInteractionAllowed(false)` turns that dialog into `errSecAuthFailed` (-25293); a locked keychain then also returns -25293. | `kc noui ...` | Fabric does not use it (deprecated API under warnings-as-errors); K11 and K12 remove the need. |
| K5 | The default ACL grants the `encrypt` authorization to any application: another process of the same user can overwrite an item's value without a dialog (`SecItemUpdate` returned 0 and the creator then read the new value). Deletion by an unlisted application fails with -25244. | `kc update` from a second binary | The Keychain cannot be trusted for integrity: the item embeds the store ID and the store holds a key-check value; a mismatch is never used and never "repaired" by overwriting (1.6). |
| K6 | Restricting the `encrypt` ACL entry through `SecACLSetContents` did not stop a foreign overwrite in the probe. | `kc addstrict` | No reliance on ACL restriction for integrity. |
| K7 | Reading or changing an item's ACL (`SecKeychainItemCopyAccess`) needs user authorization even for the creating application. | `kc grant` | The app cannot silently re-grant the agent after a signature change. |
| K10 | A bundle signed with a self-signed (untrusted) certificate gets `UNErrorDomain` code 1 from `requestAuthorization` with no prompt, and `SecItemAdd` fails with -60008. | REQUIREMENTS "Verified platform behaviour", `.tools/experiments/agent-auth`, `devsign` | Self-signed signing is forbidden for real bundles (1.6). |
| K11 | Signed with the owner's free Apple Development certificate (Personal Team, private key in the login keychain), the designated requirement is `identifier "<bundle id>" and anchor apple generic and certificate leaf[subject.CN] = "<identity>" and certificate 1[field.1.2.840.113635.100.6.2.1]`, with no per-build hash. | same | Rebuilds keep the same code identity, so Keychain ACLs and the notification permission survive rebuilds (1.6). |
| K12 | The `SMAppService.agent` launchd job whose `BundleProgram` is the main app's own executable, started with the argument that selects the headless role, runs with the main bundle identifier: it posts notifications under the permission the owner granted to the app, and reads an item the app created through LaunchServices with `SecItemCopyMatching` status 0 and no prompt, also after a rebuild and re-sign. A nested helper bundle with its own identifier can never obtain notification permission. | same | One bundle, one bundle identifier, one code identity for both roles (1.6); the agent is a process role, not a bundle (PN 1.2). |
| K13 | Processes launched directly from the development shell can read the login keychain; Keychain writes from shell-launched binaries were not retested (the probe wrote through LaunchServices). | same | Tests that write the login keychain launch the signed bundle through LaunchServices or launchd (4.2); the headless role's silent write is re-checked in wave 0 (PLAN W0.7). |
| H1 | `gethostuuid()` returns the IOPlatformUUID (stable across runs, equal to `ioreg` output) and needs `unsafe` under strict memory safety. | `hostuuid/h.swift` | Store-copy detection binds the store to the Mac; one new island file (section 7). |
| V1 | vodozemac keeps at most 40 skipped message keys per Olm receiving chain (the 41st oldest is dropped). | `vodozemac/limits.py` | Fabric's Olm uses the same limit (1.3). |
| V2 | vodozemac rejects an Olm message whose chain gap exceeds 2,000 ("message gap was too big, got 2001, max allowed 2000"). | `limits.py` | Same limit. |
| V3 | vodozemac rejects re-decryption of an already decrypted Olm message. | `limits.py` | Re-delivered to-device messages are de-duplicated before decryption so a replay is never mistaken for a wedged session (1.15). |
| V4 | Megolm decryption with a 20,000-index jump takes about 0.1 ms in vodozemac. | `limits.py` | No pre-advancing; a version-keyed ratchet cache is an optimisation only (1.20). |
| V5 | vodozemac decrypts the same Megolm message twice without complaint: replay detection is the client's job. | `limits.py` | Replay guard keyed by (session, index) with an 8-byte event-ID digest (1.20). |
| V6 | `InboundGroupSession.export_at(1)` yields `first_known_index` 1 and earlier indices are rejected. | `limits.py` | Merge by lowest first known index (1.21). |
| V7 | vodozemac `Account.max_number_of_one_time_keys` is 50; fallback and one-time key IDs are 11-character base64 counters. | `limits.py` | Fabric publishes up to 50 one-time keys (1.13). |
| V8 | vodozemac keeps old Olm receiving chains for 5 ratchet turns (a held message decrypts after 5 round trips, fails after 6). | `vodozemac/chains.py` | Same limit. |
| V9 | `Account.create_inbound_session` removes the one-time key; a second pre-key message on the same key fails with "unknown one-time key". `Session.session_matches` identifies the existing session. | `chains.py` | Pre-key messages are matched against existing sessions first, as the spec requires (1.15). |
| T1 | tuwunel silently skips a one-time key whose ID already exists for the device, whatever the content (no "already exists" error). | `src/service/users/keys.rs` `add_one_time_key` | Key-ID uniqueness is guaranteed locally by a persisted, never-reused counter, not by a server error (1.13). |
| T2 | tuwunel keeps at most `one_time_key_limit` (default 256) one-time keys per device, pruning the oldest, and hands keys out in upload order (MSC4225). | `keys.rs`, `core/config/mod.rs` | Private halves are retained for every key the server may still hold (1.13). |
| T3 | tuwunel issues rotating refresh tokens when `/login` carries `refresh_token: true`; `access_token_ttl` (default 604,800 s) and `refresh_token_ttl` are reloadable; a spent refresh token presented again inside `refresh_token_reuse_grace` (default 15 s) gets a fresh access token, outside it the device is revoked when `refresh_token_reuse_revoke` is true (default); `refresh_token_hard_logout` chooses `soft_logout` true or false on expiry. | `src/api/client/session/refresh.rs`, config docs | tuwunel is a real single-use refresh-token oracle (4.3). Note: reuse revocation after the grace window is stricter than the spec, which keeps the old token valid until the new one is used (1.10). |
| T4 | tuwunel implements MSC3967 for `/keys/device_signing/upload`: re-uploading identical keys returns success without UIA, uploading with no existing keys needs no UIA, replacing keys needs UIA. | `src/api/client/keys/upload_signing_keys.rs` | Cross-signing upload is idempotent and can be retried with the same bytes (1.28). |
| T5 | tuwunel 1.9.3 represents a guest as a local user with an empty password: `whoami.is_guest`, the `can_join` check of a join and the TURN refusal all read `is_deactivated`. `kind=guest` registration needs `allow_guest_registration`, asks no UIA even with a registration token configured, ignores `username` and `device_id`, keeps `initial_device_display_name`, and honours `refresh_token: true` (returning a 7-day token) although the spec says it must ignore it. A guest localpart cannot log in with a password (403 `M_USER_DEACTIVATED`). | `src/api/client/account/whoami.rs`, `service/membership/join.rs`, `api/client/voip.rs`, `api/client/register/register.rs`; live probe of 2026-10-16 | Fabric never asks for a guest refresh token (1.36); a guest's token is its only credential. |
| T6 | tuwunel lets a guest token call almost everything: account data, tags, push rules, receipts, read markers, typing, presence, cross-signing and signature uploads, key backup, media upload, `createRoom`, `/logout` all answer 200. It refuses only a join to a room without `m.room.guest_access` `can_join` (403 `M_FORBIDDEN`, never `M_GUEST_ACCESS_FORBIDDEN`, for the `/rooms/{roomId}/join` and `/join/{roomIdOrAlias}` forms alike; the check reads the room's state on the guest's own server before it decides between a local and a remote join, so a room that server is not yet in is refused the same way whatever its guest access), TURN credentials (403 unless `turn_allow_guests`), publishing a room to the directory (403 `M_FORBIDDEN` "Guests cannot publish to room directories", because it reads `is_deactivated` as T5 says) and UIA-guarded calls (flows `[]`). A guest's `initialSync` and peeking `/events` answer 200. When a room's guest access becomes `forbidden` it leaves a joined guest joined (the module says the server MUST set the guest's membership to `leave`); its admin command `users force-leave-room` writes the leave such a server writes, with the guest as sender. Requests without a token: `GET /publicRooms` is refused 401 `M_MISSING_TOKEN` unless `allow_public_room_directory_without_auth` is set (default false), although `list_public_rooms.yaml` declares no security for `getPublicRooms`; the profile reads are refused only when `require_auth_for_profile_requests` is set (default false), and `room_summary` is answered. `PUT /rooms/{roomId}/state/m.room.member/{userId}` (the module's state write, which `room_state.yaml` uses for `m.room.member` by its own example and its v1.18 `M_INVITE_BLOCKED` note) changes another user's membership for any sender the room's power levels allow, a guest included: `validate_member` checks the invite permission of a local invitee and appends the event. Such an invite is not the `/invite` route's federation invite: the event goes only to the servers whose users are joined to the room, so an invitee on another server whose server is not in the room never receives it. A room upgrade copies `m.room.join_rules` and `m.room.guest_access` with the other transferable state and gives memberships only to the creator and the sender (`move_creator`, `move_sender_user`), so nobody else holds an invite to the successor: a successor of an invite-only room (a direct chat) admits a guest only once a member invites it. | same probe; `src/api/client/room/upgrade.rs` (`RECOMMENDED_TRANSFERABLE_STATE_EVENT_TYPES`, lines 37-46; 357-386); `src/api/client/directory.rs`; `src/service/membership/join.rs` and `src/service/rooms/state_accessor/mod.rs` (`guest_can_join`); `src/api/router/auth.rs` (`check_auth_still_required`) and `src/core/config/mod.rs`; `src/admin/user/force_leave_room.rs`; `src/api/client/state.rs` (`validate_member`), `src/service/rooms/state_cache/update.rs` (room servers are those of joined members) and `src/service/membership/invite.rs` (`remote_invite`, reached only from `/invite`) | A 200 from tuwunel never shows that a guest may make a call: Fabric enforces the module's list itself (1.36, ES 1.3.7), and the guest suites run behind the fault proxy's guest-strict rule (ES 1.13.3). On a default tuwunel a guest's directory shows ES 1.4.7's refusal sentence, so the suites that join from the directory list run a variant that allows it (ES 1.13.3); a guest on tuwunel joins only rooms its server is already in (ES 1.4.7 words the rest). A guest invites, removes and bans through the state write (1.36, DC 9.10); on tuwunel its invite reaches users of its own server and of servers already in the room, an accepted residual (1.36) that the invite sheet hints at for a guest inviting someone on another server (ES 1.4.7). |
| T7 | tuwunel ignores `guest_access_token`: `POST /register` with it and `username` = the guest's localpart answers 400 `M_USER_IN_USE` at stage 0, before any UIA, under the registration-token flow and under open registration (`m.login.dummy`); without that `username` it registers a separate new user and the guest stays a guest. | `src/api/client/register/`, same probe | On tuwunel an upgrade ends `notOffered` (1.36); the in-place upgrade is tested through the proxy's emulation (weaker oracle, ES 4.2). |
| T8 | tuwunel's `POST /login` with a known `device_id` issues another token for that device and keeps every earlier token of the device valid (the previous token is folded into `userdeviceidtoken_index`); the Synapse-compatible `POST /_synapse/admin/v1/reset_password/{userId}` with `logout_devices: false` sets a password for any local user, a guest included, which by T5 makes it a full user with the same user ID, device, rooms and keys. | `src/api/client/session/mod.rs`, `src/service/users/device.rs`, `api/client/admin/users/reset_password.rs` | The upgrade emulation of ES 1.13.3 turns a real tuwunel guest into a real full user in place. tuwunel alone never invalidates the guest's token at an upgrade, so the emulation's `old_token` modes make the proxy answer it with 401, the case a server that replaces the token produces (1.36). |
| T9 | tuwunel's `DELETE /devices/{deviceId}` asks for UIA and then answers 200 whether or not the device still exists (`remove_device` is idempotent); `device_management.yaml` lists only 200 and 401 for it. | `src/api/client/device/devices_device.rs:107-135` | Removing an old device the server already deleted (a revoked one) succeeds after the password stage, so the old-sessions offer of 1.12 ends `removed` (1.12). |
| N1 | matrix-nio 0.26 has Olm, Megolm, to-device, key requests and forwarding, `m.dummy` unwedging, spec key export and import (pycryptodome PBKDF2-SHA512, AES-CTR, HMAC), encrypted attachments (`v2`), and to-device SAS that offers only the legacy MAC `hkdf-hmac-sha256` with key agreements `curve25519` and `curve25519-hkdf-sha256`. It has no fallback keys, withheld, cross-signing, request/ready, QR, backup, secret storage or key bundles. | `nio/crypto/*.py` | Fabric supports the legacy MAC when the peer offers nothing else (1.24); the missing features use labelled weaker oracles (4.1). |
| B1 | On this machine (release build): Ed25519 sign 48 µs, verify 26 µs; X25519 agreement 42 µs; HMAC-SHA-256 of one byte 1.0 µs; AES-256-CBC of 512 bytes 0.45 µs; HKDF-SHA-256 80 bytes 3.9 µs; PBKDF2-HMAC-SHA-512 with 500,000 iterations 153 ms. | `bench/b.swift` | Budgets of 1.33 are derived from these costs. |

Spec facts this design depends on (v1.19 source):

| # | Fact | Where |
|---|------|-------|
| S1 | `device_one_time_keys_count` may be omitted when all counts are zero; `device_unused_fallback_key_types` is required since v1.2 but older servers omit it. | `end_to_end_encryption.md` lines 2045 to 2064 |
| S2 | `soft_logout: false` (or absent) means the server destroyed the session; persisted state for that device must not be reused. `soft_logout: true` allows re-login with the same device ID. | `_index.md` lines 661 to 682 |
| S3 | The old refresh token stays valid until the new access or refresh token is used. | `_index.md` lines 635 to 638 |
| S4 | With the OAuth 2.0 API the client allocates the device ID through the `urn:matrix:client:device:<id>` scope; reusing an ID invalidates earlier tokens of that device. | `_index.md` lines 611 to 618, 2343 to 2380 |
| S5 | After any user leaves (and, in a `limited` sync, after any non-join membership event) the outbound Megolm session must rotate; a history-visibility change that flips `shared_history` also forces rotation. | `end_to_end_encryption.md` lines 1985 to 2013 |
| S6 | `m.room_key_bundle` must be sent only to correctly cross-signed devices; received bundles import only keys for that room and must show the inviter as the source. | lines 1611 to 1685 |
| S7 | When the decrypted payload contains `m.relates_to`, the cleartext copy wins. | `_index.md` lines 3591 to 3605 |
| S8 | Withheld codes include `m.history_not_shared` (added in v1.19). `m.key_backup` global account data records the backup preference (added in v1.19). | `room_key_withheld_content.yaml`, `end_to_end_encryption.md` line 1464 |
| S9 | Verification requests are ignored if older than 10 minutes or more than 5 minutes in the future; prompts dismiss 10 minutes after `timestamp` or 2 minutes after receipt; a flow times out after 10 minutes; concurrent `start` uses the lexicographic tie-break. | lines 614 to 651, 797 to 825 |
| S10 | Olm sessions per device: keep at least 4; use the one that most recently decrypted a message; create at most one replacement session per device per hour when recovering from undecryptable messages. | lines 1772 to 1865 |
| S11 | Backup `session_data` MAC is HMAC-SHA-256 over the empty string, truncated to 8 bytes (libolm compatibility). | lines 1447 to 1458 |
| S12 | A guest may call only the operations `guest_access.md` lists under "Client behaviour": room state, context, event, state by key, messages, members (since v1.1), `initialSync`, `/sync`, `/events` for previews, authenticated media download and thumbnail (since v1.12); join by room ID, leave, send (any event type since v1.2), state (since v1.2), send-to-device; the display name (set, and delete since v1.16; no other profile field), the device list, one device, its rename, `whoami` (since v1.2); key upload, query and claim. A guest registration ignores every body field except `initial_device_display_name` and the server picks the device ID. `whoami.is_guest` (v1.2) is the only way to learn that a token is a guest's: "When `true`, the user is a Guest User. When not present or `false`, the user is presumed to be a non-guest user." An upgrade is "the ordinary `register` flow" with `guest_access_token` and `username` set to the guest's localpart; `guest_access_token` is in the module's prose only, not in `registration.yaml`'s schema, and nothing says what an upgrade keeps. Joining is listed only as `POST /rooms/{roomId}/join`, which has no `via` parameter (`joining.yaml`). The state write is listed for every event type, `m.room.member` included, which `room_state.yaml` documents through that endpoint (its example body is a membership, and since v1.18 its 403 names `M_INVITE_BLOCKED` "if the `eventType` is `m.room.member` and the `membership` is `invite`"), so a guest may invite, remove, ban and unban through it as the room's power levels allow; the dedicated `/invite`, `/kick`, `/ban` and `/unban` routes are not listed. | `modules/guest_access.md`; `registration.yaml`; `whoami.yaml`; `joining.yaml`; `room_state.yaml` |
| S13 | Since v1.18 a homeserver MUST accept `m.room.redaction` through `PUT /rooms/{roomId}/send/{eventType}/{txnId}` for every room version. | `room_send.yaml` |
| S14 | An OAuth 2.0 aware client MUST NOT use `/register` when the server offers `m.login.sso` with `oauth_aware_preferred: true` (v1.18), and MUST offer only that flow then; the OAuth 2.0 API has no way to obtain a guest. Fabric honours the flag whatever `/versions` lists and offers only the OAuth path there (ES 1.4.3, CR-W12-45); the sign-in page's registration probe (`POST /register` with `{}`) is sent only where the legacy form is the page's way to create an account, so such a server never sees it (CR-W11-29). | `registration.yaml` warning; `_index.md` "OAuth 2.0 aware clients"; `definitions/sso_login_flow.yaml` |

---

## 1. Design

### 1.1 Component map

| Component | Target / folder | Responsibility | Isolation | Owner-only |
|-----------|-----------------|----------------|-----------|------------|
| Primitives | FabricCrypto `Primitives/` | X25519, Ed25519 (CryptoKit), HKDF and HMAC on `HMAC<SHA256>`, AES-CBC/CTR and PBKDF2 (CommonCrypto island), constant-time compare and Base64, key validation, random bytes. | pure | no |
| Olm, Megolm | FabricCrypto `Olm/`, `Megolm/` | Ratchets, message codecs, session keys; value states in, successor states out. | pure | no |
| SAS, QR, SSSS, backup, attachment, export ciphers | FabricCrypto `SAS/`, `QR/`, `SecretStorage/`, `Backup/`, `Attachments/`, `Export/` | Pure codecs and ciphers; streaming where sizes are unbounded. | pure | no |
| Wire models | FabricProtocol `Crypto/` | Typed views over raw JSON for every key, to-device and verification object; open enums with `unknown(String)`. | values | no |
| `CryptoIngest` | FabricE2EE `Ingest/` | To-device events, key metadata, room decryption inside the sync batch transaction (backbone 2.2 steps 2, 3, 5). | inside the writer | yes |
| `DecryptionService` | FabricE2EE `Decryption/` | Pre-decryption (`@concurrent`, version-stamped), in-transaction decryption, replay guard, undecryptable index, re-decryption jobs. | `@concurrent` + writer | decryption with commit: yes |
| `EncryptionService` | FabricE2EE `Encryption/` | The single encryption decision, recipient resolution, sharing policy, key-share outbox, Megolm encrypt step. | inside transactions | yes |
| `DeviceTracker` | FabricE2EE `Devices/` | Tracked users, dirty marking, `/keys/query`, `/keys/claim`. | intents | yes |
| `OlmSessionManager` | FabricE2EE `Olm/` | Session selection, creation, to-device send outbox, unwedging. | inside transactions | yes |
| `KeyMaintenance` | FabricE2EE `Keys/` | Device keys, one-time and fallback key lifecycle. | intents | yes |
| `KeySharing` | FabricE2EE `KeySharing/` | Outgoing and incoming key requests, forwarding, withheld notices. | intents | yes |
| `TrustGraph` | FabricE2EE `Trust/` | Cross-signing validation, identity pins, device and message trust, own identity state. Pure evaluation over a snapshot. | readers | no |
| `VerificationMachine` | FabricE2EE `Verification/` | Request/ready/start framework, SAS, QR, self-verification, signature upload, secret sharing. | inside transactions | yes |
| `SecretStorage` | FabricE2EE `SecretStorage/` | 4S reading and writing, recovery validation, configuration verdict. | intents, readers | writes: yes |
| `KeyBackup` | FabricE2EE `Backup/` | Backup version state, trust, upload, restore, on-demand fetch. | jobs, intents | yes |
| `IdentityOperations` | FabricE2EE `Identity/` | Journaled bootstrap, reset, recovery-key change, backup reset; device bootstrap checklist; identity gate and rollback marker. | intents | yes |
| `HistorySharing` | FabricE2EE `History/` | Key bundle construction on invite and import on join. | intents, jobs | yes |
| `KeyTransfer` | FabricE2EE `Export/` | Streaming key export and import. | jobs | import: yes |
| `RetiredStoreSalvage` | FabricE2EE `Salvage/` | `e2ee.salvageRetired`: a new store imports the inbound sessions of the user's retired stores, and the verified pins of those this Mac created, once per source (1.11). Reads each source through a protocol FabricRuntime implements over FabricAccount's `RetiredStores` and `StoreCustody` and FabricStore's `StoreOpening`. | job | yes |
| `KeyCustodian` | FabricAccount `Keychain/` | The only Keychain user: sealing keys, pending-logout credentials; implements `SealingKeyProvider`. | actor + dedicated thread | no |
| `StoreCustody`, `CustodyMirror` | FabricAccount `Binding/` | Store-to-key binding, copy and rollback detection (host UUID, custody watermark), retirement; the owner's lease-scoped mirror of the watermark into the Keychain item. | before any open; mirror lease-scoped | mirror: yes |
| `CredentialStore`, `TokenRefresher` | FabricAccount `Credentials/` | `CredentialSource`; refresh only by the owner. | actors | refresh: yes |
| `LoginFlows` | FabricAccount `Login/` | Discovery, password, SSO, OAuth (code and device grants), registration, UIA engine. | actor | app only |
| `AccountCreation`, `CreationRecovery` | FabricAccount `Login/` | A new device's account from its grant, and the finish or undo of a creation an earlier process left `creating`, read from the creation transaction's own row (1.9). | actor | app only |
| `AccountRegistry` | FabricAccount `Registry/` | `registry.sqlite` rows and lifecycle compare-and-set; logout journal runner. | actor | no |
| `AccountManagement` | FabricAccount `AccountManagement/` | Devices (list, rename, delete), password change, deactivation, administrative contacts, OAuth account-management URLs. | intents | yes |
| `GuestUpgrade` | FabricAccount `Guests/` | The guest upgrade journal (`guest_upgrade`), its outcome checks and recovery (1.36). | actor; commits through the owner's writer | app only |

### 1.2 Ground rules for this subsystem

These refine the backbone rules B1 to B7 for crypto and identity.

| Rule | Statement | Enforced by |
|------|-----------|-------------|
| E1 Mutate crypto only in a fenced transaction | Every API that changes Olm, Megolm, key, device-list, trust or verification state takes `inout WriteTransaction` and reads the state it changes inside that transaction. Read-only paths (pre-decryption with inbound sessions, decrypted payloads, trust evaluation) take `borrowing ReadTransaction` and have no way to write back. | API shape (backbone 3.4); `CryptoState/` repositories take `borrowing ReadTransaction` or `inout WriteTransaction` only. |
| E2 Successor state before output | FabricCrypto operations return the successor state together with the output in one struct. The caller persists the successor in the same transaction that stores or releases the output. A ciphertext, a plaintext acted upon, or a published key never exists without its successor committed first (power-safe, backbone 2.4). | Return types (`OlmEncryption`, `MegolmEncryption`, `InboundCreation`); test BB-A12 and 4.3. |
| E3 No Optional in crypto lookups | Repository queries return domain enums (`found`, `confirmedAbsent`, ...). | Lint L3 over `CryptoState/`. |
| E4 Provenance is recorded, never inferred | Every inbound Megolm session, decrypted event and verified key records where it came from. Authenticity is computed from those records at read time. | Schema columns `provenance`, `sender_evidence`; `MessageTrustEvaluator`. |
| E5 Nothing is destroyed without consent | No Keychain item, store, key, backup version or device is deleted except through `DestructiveConsent` (backbone 5.4) or the logout journal. Unavailability never writes. | Lint L5; custody tests 4.3. |
| E6 Outcomes are observed effects | A verification is `verified` only when the uploaded signature is read back from `/keys/query`; an identity operation step completes only on read-back; a backup is current only after `GET /room_keys/version` names it. | `Verification.readBack` on those intent steps. |
| E7 Every security operation ends typed | Verification flows, identity operations, recovery validation, backup operations and login end in a typed terminal or parked state that the UI must switch over exhaustively. | Enum result types; UI tests (ES). |
| E8 One decision per concern | One encryption decision (`EncryptionService.decide`), one sharing policy (`SharingPolicy.evaluate`), one trust function (`TrustGraph`), one secret store (`KeyCustodian`), one configuration verdict (`ConfigurationVerdict.evaluate`). | Single implementations; no other target links Security or writes crypto tables. |
| E9 Persisted deadlines use server time | A persisted time is a `ServerInstant`: milliseconds on the user's homeserver clock, taken from the HTTP `Date` header of a response (`Received.serverDate`) or derived from the newest one seen, never from `origin_server_ts` or `unsigned.age`, which carry the sending server's clock (backbone 3.7, F21). Local clocks never enter the store. In-memory deadlines use `ContinuousClock` or `SuspendingClock`. | Schema; review; `serverInstantNeverDerivesFromEventTimestamps` (IT; the `skewed-age` proxy profile shifts `origin_server_ts` ten years and `age` two hours while the proxy serves the fixed `Date` of its virtual clock: the validation, supersession and repair instants each equal that sync's `Date` exactly, and every shifted event time lies more than a year after it). |
| E10 Secrets are unloggable | Every secret-bearing type in this subsystem wraps `SecretBytes` or another backbone wrapper and adds no printable conformance. | Backbone 7.3, `scripts/check-unloggable.sh` extended with EI types. |

### 1.3 FabricCrypto: primitives and protocols

FabricCrypto has no I/O and no state. Every function is a pure transform;
CPU-heavy entry points used in bulk are `@concurrent` (lint L7). Randomness
comes only from `SystemRandomNumberGenerator` (arc4random, a CSPRNG on
Darwin) through one `RandomBytes` function, so tests can inject a seeded
generator through a test-support overload in FabricTestDoubles.

```swift
/// Why a received key cannot be used.
package enum KeyValidationError: Error, Sendable, Equatable {
    /// Wrong number of bytes for the algorithm.
    case wrongLength(expected: Int, found: Int)
    /// A Curve25519 low-order point (canonical or non-canonical encoding), including all-zero.
    case lowOrderPoint
    /// Not valid unpadded or padded Base64.
    case badEncoding
}

/// A validated Curve25519 public key (identity, one-time, fallback, ratchet, ephemeral).
package struct Curve25519PublicKey: Sendable, Hashable {
    /// The 32 key bytes; public material, logged only hash-masked.
    package let bytes: [UInt8]
    /// Validates length and rejects the low-order points before any agreement uses the key.
    package init(validating bytes: [UInt8]) throws(KeyValidationError)
}

/// A validated Ed25519 public key (device, cross-signing, Megolm signing).
package struct Ed25519PublicKey: Sendable, Hashable {
    /// The 32 key bytes.
    package let bytes: [UInt8]
    /// Validates length and point decoding through CryptoKit.
    package init(validating bytes: [UInt8]) throws(KeyValidationError)
    /// Verifies a signature over exact bytes; never compares signature bytes (CryptoKit signs randomised).
    package func verifies(_ signature: Ed25519Signature, over message: [UInt8]) -> SignatureCheck
}

/// The result of a signature check.
package enum SignatureCheck: Sendable, Equatable {
    /// The signature is valid for the key and message.
    case valid
    /// The signature does not verify.
    case invalid
}

/// X25519 agreement that refuses a non-contributory (all-zero) result, matching vodozemac.
package enum KeyAgreement {
    /// Computes the shared secret; the bytes leave CryptoKit only in `SharedSecretBytes.swift` (island).
    static func agree(_ ours: Curve25519PrivateKey, _ theirs: Curve25519PublicKey)
        throws(KeyAgreementError) -> SecretBytes
}

/// RFC 5869 HKDF-SHA-256 built on `HMAC<SHA256>` so no key bytes are read through unsafe APIs.
package enum HKDF {
    /// Derives `length` bytes; `salt` of `.zero` means 32 zero bytes (the spec's "default salt").
    static func sha256(input: SecretBytes, salt: HKDFSalt, info: [UInt8], length: Int) -> SecretBytes
}

/// Constant-time operations on secret material.
package enum ConstantTime {
    /// Compares two byte sequences without data-dependent branches or early exit.
    static func equal(_ a: SecretBytes, _ b: [UInt8]) -> ByteEquality
    /// Decodes Base64 (padded or unpadded) without table lookups indexed by secret data.
    static func decodeBase64(_ text: String) throws(KeyValidationError) -> SecretBytes
}
```

Olm and Megolm are value states with successor-returning operations (E2).
Their private parts are not `Codable` and not printable; the persisted form
is Fabric's own versioned binary encoding (`CryptoStateCodec`), sealed by the
store codec. There is no libolm pickle import: Fabric has no legacy store to
migrate, so the vodozemac#382 class (off-by-one in a pickle importer) cannot
occur.

```swift
/// Long-term private keys of this device; never printable, never Codable.
package struct OlmAccountSecrets: Sendable {
    /// Curve25519 identity private key.
    package let identityKey: SecretBytes
    /// Ed25519 device signing private key.
    package let signingKey: SecretBytes
}

/// The complete ratchet state of one Olm session.
package struct OlmSessionState: Sendable {
    /// Session ID: unpadded Base64 of SHA-256(identity key A ‖ base key A ‖ one-time key B).
    package let sessionId: OlmSessionId
    /// Root key, sending chain and up to five receiving chains, each with up to forty skipped keys.
    package let ratchet: OlmRatchet
    /// Whether a message from the peer has been decrypted (pre-key messages stop then).
    package let establishment: OlmEstablishment
}

/// An Olm encryption together with the state that must be committed first.
package struct OlmEncryption: Sendable {
    /// The session after the chain advanced.
    package let successor: OlmSessionState
    /// The message to release only after `successor` is committed.
    package let message: OlmMessage
}

/// An Olm decryption together with the state that must be committed with any effect of the plaintext.
package struct OlmDecryption: Sendable {
    /// The session after the receiving chain advanced (skipped keys stored).
    package let successor: OlmSessionState
    /// The decrypted payload bytes.
    package let plaintext: SecretBytes
}

/// A new inbound session created from a pre-key message.
package struct InboundCreation: Sendable {
    /// The session to store in the same transaction that deletes the one-time key.
    package let session: OlmSessionState
    /// The payload of the pre-key message.
    package let plaintext: SecretBytes
}

/// Why an Olm operation failed; the classification feeds the undecryptable and unwedge logic.
package enum OlmError: Error, Sendable, Equatable {
    /// Message bytes do not parse (version, varints, field lengths, MAC length).
    case malformedMessage
    /// MAC check failed.
    case badMac
    /// The message key was already used or dropped (replay, or beyond 40 skipped keys).
    case messageKeyUnavailable
    /// The chain gap exceeds 2,000.
    case gapTooLarge(Int)
    /// The receiving chain is older than the five kept.
    case chainTooOld
    /// The pre-key message names a one-time key whose private half is not held.
    case unknownOneTimeKey
    /// A key in the message is invalid.
    case invalidKey(KeyValidationError)
}

/// Olm protocol operations (`content/olm-megolm/olm.md`).
package enum Olm {
    /// Limits copied from vodozemac 0.10 and checked by the interop limit tests (V1, V2, V8).
    static let maxSkippedKeysPerChain = 40
    /// Largest accepted chain gap.
    static let maxChainGap = 2_000
    /// Receiving chains kept.
    static let maxReceivingChains = 5
    /// Creates an outbound session from the peer's identity key and a claimed one-time or fallback key.
    static func createOutbound(_ account: OlmAccountSecrets, peerIdentity: Curve25519PublicKey,
                               peerOneTimeKey: Curve25519PublicKey) throws(OlmError) -> OlmSessionState
    /// Creates an inbound session; the caller supplies the private one-time key and deletes it in the same transaction.
    static func createInbound(_ account: OlmAccountSecrets, message: OlmPreKeyMessage,
                              oneTimeKey: SecretBytes) throws(OlmError) -> InboundCreation
    /// Whether a pre-key message belongs to an existing session (checked before `createInbound`).
    static func matches(_ session: OlmSessionState, _ message: OlmPreKeyMessage) -> SessionMatch
    /// Encrypts with the sending chain, creating a new ratchet key when the previous turn was the peer's.
    static func encrypt(_ session: OlmSessionState, _ plaintext: [UInt8]) throws(OlmError) -> OlmEncryption
    /// Decrypts, storing skipped keys up to the limits.
    static func decrypt(_ session: OlmSessionState, _ message: OlmMessage) throws(OlmError) -> OlmDecryption
}

/// Megolm outbound state: the four-part ratchet, the session signing key and the next index.
package struct MegolmOutboundState: Sendable {
    /// Session ID: the Base64 Ed25519 public signing key.
    package let sessionId: MegolmSessionId
    /// Ratchet at `nextIndex`.
    package let ratchet: MegolmRatchet
    /// Session signing private key.
    package let signingKey: SecretBytes
    /// Index of the next message.
    package let nextIndex: MessageIndex
}

/// A Megolm encryption with the successor that must commit before the ciphertext is released.
package struct MegolmEncryption: Sendable {
    /// The session after the ratchet advanced.
    package let successor: MegolmOutboundState
    /// The signed ciphertext.
    package let message: MegolmMessage
    /// The index used.
    package let index: MessageIndex
}

/// Megolm operations (`content/olm-megolm/megolm.md`).
package enum Megolm {
    /// A new outbound session.
    static func newOutbound() -> MegolmOutboundState
    /// Encrypts one payload.
    static func encrypt(_ session: MegolmOutboundState, _ plaintext: [UInt8]) -> MegolmEncryption
    /// The signed session key (version 2) at the current index, for `m.room_key`.
    static func sessionKey(_ session: MegolmOutboundState) -> MegolmSessionKey
    /// The unsigned exported key (version 1) of an inbound session at an index, for forwarding, backup, export, bundles.
    static func export(_ session: MegolmInboundState, at index: MessageIndex) throws(MegolmError) -> MegolmExportedKey
    /// Decrypts; `cache` holds advanced ratchets keyed by session row version (an optimisation, never state).
    @concurrent static func decrypt(_ session: MegolmInboundState, _ message: MegolmMessage,
                                    cache: MegolmRatchetCache) async throws(MegolmError) -> MegolmDecryption
}
```

| Primitive or protocol | Construction | Strictness choices (match vodozemac) | Oracle |
|----------------------|--------------|--------------------------------------|--------|
| X25519 | CryptoKit `Curve25519.KeyAgreement` | Reject low-order inputs and all-zero output. | vodozemac `Account`/`Session` interop, both directions, including an all-zero key (L2); RFC 7748 vectors (L4). |
| Ed25519 | CryptoKit `Curve25519.Signing` | Verify only; signatures over canonical JSON of the original bytes minus `signatures` and `unsigned` (backbone 8.4). | tuwunel verifies Fabric's `/keys/signatures/upload` signatures with canonical JSON (L1); vodozemac `Ed25519PublicKey.verify_signature` (L2); RFC 8032 vectors (L4). |
| HKDF-SHA-256 | Own, on `HMAC<SHA256>` | RFC 5869 exactly. | RFC 5869 vectors (L4); indirectly every vodozemac interop test (L2). |
| AES-256-CBC, AES-256-CTR, PBKDF2-HMAC-SHA-512 | CommonCrypto (`CommonCryptoShim.swift` island) | PKCS#7 padding checked strictly on decrypt (vodozemac rejects malformed padding, element-meta#2338). | pycryptodome and pyca/cryptography computations in the Python drivers (L3); NIST SP 800-38A vectors (L4). |
| Olm | Own (`Olm/`) | Limits V1, V2, V8; MAC 8 bytes; message version 3; pre-key messages matched before creating sessions (V9). | nio and vodozemac `Session` both directions including skipped, reordered, replayed, oversized-gap and corrupted messages; accept/reject agreement asserted per case (L1, L2). |
| Megolm | Own (`Megolm/`) | Session key v2 signed, export v1; signature verified on every message; index replay handled by the client (V5). | nio rooms (L1); vodozemac `GroupSession`/`InboundGroupSession`, `export_at`, `import_session` (L2). |
| SAS | Own (`SAS/`), emoji table generated from `data-definitions/sas-emoji.json` (backbone G7) | Key agreement `curve25519-hkdf-sha256` preferred, `curve25519` accepted; MAC `hkdf-hmac-sha256.v2` preferred, legacy `hkdf-hmac-sha256` only when the peer offers nothing else (N1). | nio to-device SAS (L1, legacy MAC); vodozemac `Sas`, `EstablishedSas.bytes`, `calculate_mac`, `calculate_mac_invalid_base64` (L2); spec decimal bit layout (L4). |
| Backup cipher `m.megolm_backup.v1.curve25519-aes-sha2` | Own (`Backup/`) | Empty-string truncated MAC (S11); strict padding. | vodozemac `PkEncryption`/`PkDecryption` both directions including malformed padding (L2). |
| SSSS `m.secret_storage.v1.aes-hmac-sha2` | Own (`SecretStorage/`) | Accept padded and unpadded Base64; IV bit 63 cleared; key check optional. | Python driver with pycryptodome HKDF/AES-CTR/HMAC/PBKDF2 per spec (L3). |
| Recovery key encoding | Own | `0x8B 0x01` prefix, XOR parity, base58 Bitcoin alphabet, whitespace ignored, space every 4 characters. | The appendix procedure implemented independently in Python; 1,000 random keys round-tripped both ways (L3). |
| Attachment cipher | Own (`Attachments/`, streaming CTR) | 64-bit random IV half, 64-bit counter starting at zero; SHA-256 over ciphertext verified before plaintext is exposed. | nio `encrypt_attachment`/`decrypt_attachment` both directions (L1). |
| Key export | Own (`Export/`, streaming) | Version `0x01`, PBKDF2-HMAC-SHA-512 with 500,000 rounds on export (import accepts 1 to 10,000,000), IV bit 63 cleared, HMAC-SHA-256 trailer. | nio `export_keys`/`import_keys` both directions (L1). |
| Verification QR | Own (`QR/`) | Exact byte layout, version `0x02`, modes `0x00` to `0x02`; malformed payloads are typed errors. | Spec example bytes (L4); fuzzing (4.3). |
| Canonical JSON | FabricJSON (DC) | Code-point key order, integer range ±(2^53 − 1). | Property test against Python `json.dumps(sort_keys=True, separators=(",", ":"), ensure_ascii=False)` on 10,000 random objects (L3). |

### 1.4 Wire models (FabricProtocol `Crypto/`)

Every object below is a typed view over `RawJSON` (backbone 8.2, 8.3). Signed
objects keep their exact bytes, and unknown fields survive. Open sets
(`algorithm`, withheld `code`, verification `method`, `key_agreement_protocol`,
`hash`, `message_authentication_code`, `short_authentication_string`,
cancellation `code`, secret names, `passphrase.algorithm`) have
`case unknown(String)` and re-encode verbatim.

| Model | Spec source | Strict fields (security) | Lenient fields |
|-------|-------------|-------------------------|----------------|
| `DeviceKeysObject` | `definitions/device_keys.yaml` | `user_id`, `device_id`, `keys`, `signatures`, `algorithms` | `unsigned.device_display_name` |
| `SignedKeyObject` (one-time, fallback) | `definitions/one_time_keys.yaml` | `key`, `signatures` | `fallback` (default false) |
| `CrossSigningKeyObject` | `definitions/cross_signing_key.yaml` | `user_id`, `usage`, `keys`, `signatures` | |
| `OlmPayload` | `definitions/olm_payload.yaml` | `sender`, `recipient`, `recipient_keys.ed25519`, `keys.ed25519`, `sender_device_keys` (validated when present) | |
| `RoomKeyContent`, `ForwardedRoomKeyContent` | `m.room_key`, `m.forwarded_room_key` | `algorithm`, `room_id`, `session_id`, `session_key`, `sender_claimed_ed25519_key` | `shared_history` (absent is false), `forwarding_curve25519_key_chain` (array; a string form is accepted, matrix-rust-sdk#3247) |
| `RoomKeyWithheldContent` | `components/room_key_withheld_content.yaml` | `algorithm`, `sender_key`, `code` | `reason` |
| `RoomKeyRequestContent`, `SecretRequestContent`, `SecretSendContent` | `m.room_key_request`, `m.secret.request`, `m.secret.send` | `action`, `request_id`, `requesting_device_id`, `secret` | `body` |
| `VerificationContent` (request, ready, start, accept, key, mac, done, cancel; to-device and in-room) | `m.key.verification.*`, `m.room.message$m.key.verification.request` | `transaction_id` or `m.relates_to.event_id`, `from_device`, `commitment`, `key`, `mac`, `keys` | `reason` |
| `BackupAuthData`, `BackupSessionData`, `BackedUpSessionData` | `key_backup_auth_data.yaml`, `key_backup_session_data.yaml` | `public_key`, `ciphertext`, `mac`, `ephemeral`, `session_key` | `sender_claimed_keys` (optional, matrix-rust-sdk#3211), `shared_history` |
| `SecretStorageKeyDescription`, `EncryptedSecret`, `DefaultKey` | `secrets.md` | `algorithm`, `iv`, `mac`, `ciphertext`, `key` | `name`, `passphrase.bits` (default 256) |
| `RoomKeyBundle`, `RoomKeyBundleContent` | `room_key_bundle.yaml`, `m.room_key_bundle` | `room_id`, `file` | `withheld` |
| `ExportedSessionData` | `megolm_export_session_data.yaml` | `session_key`, `session_id`, `room_id` | `sender_claimed_keys`, `shared_history` |
| `EncryptedFile` | `definitions/encrypted_file.yaml` | `url`, `key.k`, `key.alg` (`A256CTR`), `iv`, `hashes.sha256`, `v` (`v2`) | `key_ops`, `ext` |
| `RollbackMarker` (Fabric account data `app.fabric.rollback_marker.<device_id>`) | Fabric-defined | `store_id`, `watermark`, `v` | |

### 1.5 Persistent schema

Two schema modules live in the account store (backbone 3.1, 3.8): `account`
(FabricAccount) and `e2ee` (FabricE2EE). Identifiers are DC's interned
integer IDs (`*_nid`, backbone 8.5). Columns marked "sealed" hold DC's sealed
blobs (AES-GCM under the store's sealing key, associated data binding table,
column and primary key). Enum columns hold the code of the Swift enum named
in the comment; an unknown code reads as `StoreFailure.corruptRow`, never as
a default. `NULL` appears only where the Swift side is an `Optional` whose
absence is certain.

```sql
-- schema module "account" (FabricAccount)

CREATE TABLE identity_binding (
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  store_id       BLOB    NOT NULL,   -- equals store_meta.store_id; also embedded in the Keychain item value
  user_nid       INTEGER NOT NULL,
  device_id      TEXT    NOT NULL,
  host_uuid      BLOB    NOT NULL,   -- gethostuuid() at creation (H1)
  key_check      BLOB    NOT NULL,   -- HMAC-SHA-256(sealing key, "fabric.sealing.check" ‖ store_id)
  watermark      INTEGER NOT NULL,   -- CustodyWatermark: +1 in every transaction that advances outbound crypto state;
                                     --   mirrored into the Keychain item before any output of it leaves the process (1.7)
  boot_session   BLOB    NOT NULL,   -- kern.bootsessionuuid of the last boot-session change handled (backbone F20, 1.7)
  gate           INTEGER NOT NULL,   -- IdentityGateState: 1 pending, 2 confirmed
  gate_basis     INTEGER NOT NULL DEFAULT 1, -- GateBasis: 1 serverMarker, 2 localEvidence (a guest's, 1.7, 1.36)
  device_since   INTEGER,            -- ServerInstant ms of the first committed sync batch; NULL before it (UTD reasons, 1.20)
  created_build  INTEGER NOT NULL
) STRICT;

CREATE TABLE credentials (
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  generation     INTEGER NOT NULL,   -- CredentialGeneration: +1 in the transaction that stores new tokens
  auth_api       INTEGER NOT NULL,   -- AuthAPI: 1 legacy, 2 oauth
  access_token   BLOB    NOT NULL,   -- sealed AccessToken
  refresh_token  BLOB,               -- sealed RefreshToken; NULL when the server issued none (every legacy login asks for one, 1.9)
  oauth_session  BLOB,               -- sealed OAuthSession (issuer, client_id, token and revocation endpoints); NULL for legacy
  refresh_state  INTEGER NOT NULL,   -- RefreshState: 1 idle, 2 inFlight (a refresh request with this generation's refresh
                                     --   token may have reached the server; the next owner replays it first, 1.10),
                                     --   3 refused (module version 4: the server refused the refresh token, now NULL; the
                                     --   session ends as refreshTokenExpired at the access token's first rejection, in
                                     --   whichever process owns it then)
  refresh_due_at INTEGER,            -- ServerInstant ms: issue time plus half the lifetime (`expires_in_ms`), on the
                                     --   account's clock once the response's Date was taken into it; NULL when the server
                                     --   gave the token no lifetime (1.10)
  expires_at     INTEGER,            -- ServerInstant ms: issue time plus the lifetime; NULL exactly when refresh_due_at is
  access         INTEGER NOT NULL DEFAULT 1, -- TokenAccess of the token this row holds: 1 member, 2 guest; any other code
                                     --   reads as guest, the narrower rule (1.36)
  CHECK ((refresh_due_at IS NULL) = (expires_at IS NULL))
) STRICT;

CREATE TABLE guest_upgrade (       -- the guest upgrade journal, at most one row (1.36)
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  step           INTEGER NOT NULL,   -- GuestUpgradeStep: 1 requested, 2 credentialsCommitted, 3 answeredOnAnotherDevice
  started_at     INTEGER NOT NULL,   -- ServerInstant ms of the attempt's start
  new_device_id  TEXT,               -- the device the server answered with; set exactly when step = 3
  CHECK ((step = 3) = (new_device_id IS NOT NULL))
) STRICT;

CREATE TABLE device_bootstrap (
  item       INTEGER PRIMARY KEY,    -- BootstrapItem code (1.12)
  state      INTEGER NOT NULL,       -- BootstrapState: 1 pending, 2 done, 3 declined
  intent_id  BLOB                    -- intent driving the item; NULL when none is in flight
) STRICT, WITHOUT ROWID;

CREATE TABLE identity_session (     -- one row per identity server the account used (module version 3, 1.37)
  server     TEXT    PRIMARY KEY,    -- IdentityServerURL text; also the sealed token's row key
  token      BLOB,                   -- sealed IdentityAccessToken from /_matrix/identity/v2/account/register; NULL
                                     --   while Fabric holds none for the server (not yet registered, or logged out)
  unhashed   INTEGER NOT NULL DEFAULT 1 -- UnhashedLookupConsent: 1 notGiven, 2 given (the user's consent to clear-text
                                     --   lookups a none-only /hash_details needs; a new server starts without it)
) STRICT, WITHOUT ROWID;

-- schema module "e2ee" (FabricE2EE)

CREATE TABLE olm_account (
  id                INTEGER PRIMARY KEY CHECK (id = 1),
  curve25519        BLOB    NOT NULL,  -- identity public key
  ed25519           BLOB    NOT NULL,  -- device signing public key
  secrets           BLOB    NOT NULL,  -- sealed OlmAccountSecrets
  next_key_counter  INTEGER NOT NULL,  -- next one-time/fallback key ID; never reused, never decremented (T1)
  device_keys       BLOB    NOT NULL,  -- exact signed device_keys bytes
  device_keys_state INTEGER NOT NULL   -- Publication: 1 unpublished, 2 uploading, 3 published
) STRICT;

CREATE TABLE prekey (
  key_id         TEXT    PRIMARY KEY,  -- 11-character Base64 counter (V7)
  kind           INTEGER NOT NULL,     -- PreKeyKind: 1 oneTime, 2 fallback
  public_key     BLOB    NOT NULL,
  secret         BLOB    NOT NULL,     -- sealed Curve25519 private key
  state          INTEGER NOT NULL,     -- PreKeyState: 1 generated, 2 uploading, 3 published, 4 superseded (fallback only)
  batch_id       BLOB,                 -- upload intent while generated or uploading
  signed_json    BLOB    NOT NULL,     -- exact signed object bytes that are (or will be) uploaded
  superseded_at  INTEGER,              -- ServerInstant ms when a replacement fallback was published
  created_seq    INTEGER NOT NULL,
  CHECK ((state IN (1, 2)) = (batch_id IS NOT NULL)),
  CHECK ((state = 4) = (superseded_at IS NOT NULL))
) STRICT, WITHOUT ROWID;
CREATE INDEX prekey_by_state ON prekey (kind, state);

CREATE TABLE otk_report (               -- the last authoritative server count (1.13)
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  signed_count   INTEGER NOT NULL,       -- unclaimed signed_curve25519 keys on the server
  source         INTEGER NOT NULL,       -- CountSource: 1 syncResponse, 2 uploadResponse
  observed_seq   INTEGER NOT NULL,       -- commit that recorded it
  confirm_state  INTEGER NOT NULL        -- CountConfirmation: 1 none, 2 requested (empty upload in flight)
) STRICT;

CREATE TABLE olm_session (
  session_id     TEXT    PRIMARY KEY,
  peer_curve     BLOB    NOT NULL,       -- peer identity key
  state          BLOB    NOT NULL,       -- sealed OlmSessionState
  origin         INTEGER NOT NULL,       -- OlmOrigin: 1 outbound, 2 inbound
  last_used_seq  INTEGER NOT NULL,       -- commit of creation or of the last successful decryption (S10)
  row_version    INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
CREATE INDEX olm_session_by_peer ON olm_session (peer_curve, last_used_seq DESC);

CREATE TABLE olm_seen (                  -- idempotent re-delivery (C40, V3)
  digest         BLOB    PRIMARY KEY,    -- SHA-256(sender curve ‖ message type ‖ ciphertext body)
  seen_seq       INTEGER NOT NULL
) STRICT, WITHOUT ROWID;

CREATE TABLE olm_repair (                -- unwedging, at most one new session per peer per hour (S10)
  peer_curve     BLOB    PRIMARY KEY,
  last_repair_at INTEGER NOT NULL,       -- ServerInstant ms
  intent_id      BLOB                    -- repair intent in flight
) STRICT, WITHOUT ROWID;

CREATE TABLE tracked_user (
  user_nid       INTEGER PRIMARY KEY,
  tracking       INTEGER NOT NULL,       -- Tracking: 1 tracked, 2 untracked (left all encrypted rooms)
  list_state     INTEGER NOT NULL,       -- DeviceListState: 1 neverQueried, 2 fresh, 3 dirty, 4 failing
  dirty_gen      INTEGER NOT NULL,       -- +1 on every dirty mark
  applied_gen    INTEGER,                -- dirty_gen covered by the last applied query
  fresh_seq      INTEGER,                -- commit of the last applied query (DeviceListState.fresh(asOf:))
  validated_at   INTEGER,                -- ServerInstant ms of the last applied query
  failures       INTEGER NOT NULL,       -- consecutive failed queries
  CHECK ((applied_gen IS NULL) = (fresh_seq IS NULL))
) STRICT;

CREATE TABLE device (
  user_nid       INTEGER NOT NULL,
  device_id      TEXT    NOT NULL,
  ed25519        BLOB    NOT NULL,
  curve25519     BLOB    NOT NULL,
  signed_json    BLOB    NOT NULL,       -- raw device_keys object as received
  listing        INTEGER NOT NULL,       -- DeviceListing: 1 listed, 2 deleted (kept for attribution)
  conflict       INTEGER NOT NULL,       -- KeyConflict: 1 none, 2 serverChangedKeys (new keys refused)
  first_seen_seq INTEGER NOT NULL,
  PRIMARY KEY (user_nid, device_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX device_by_curve ON device (curve25519);

CREATE TABLE cross_signing_key (
  user_nid       INTEGER NOT NULL,
  usage          INTEGER NOT NULL,       -- KeyUsage: 1 master, 2 selfSigning, 3 userSigning
  public_key     BLOB    NOT NULL,
  signed_json    BLOB    NOT NULL,
  validity       INTEGER NOT NULL,       -- SignatureCheck: 1 valid, 2 invalid
  PRIMARY KEY (user_nid, usage)
) STRICT, WITHOUT ROWID;

CREATE TABLE identity_pin (
  user_nid       INTEGER PRIMARY KEY,
  master_key     BLOB    NOT NULL,
  state          INTEGER NOT NULL,       -- PinState: 1 pinned, 2 verified, 3 changedUnacknowledged, 4 verifiedThenChanged
  previous_key   BLOB,
  CHECK ((state IN (3, 4)) = (previous_key IS NOT NULL))
) STRICT;

CREATE TABLE held_signature_refusal (    -- a verified pin whose signature the server refused (1.12 heldVerificationsSigned)
  user_nid       INTEGER NOT NULL,
  master_key     BLOB    NOT NULL,       -- the pin's master key the refused signature covered
  signer_key     BLOB    NOT NULL,       -- our user-signing public key that made it
  PRIMARY KEY (user_nid, master_key, signer_key)
) STRICT, WITHOUT ROWID;

CREATE TABLE sharing_policy_account (    -- the account's sharing policy (1.18); no row: SharingPolicy.accountDefault
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  policy         INTEGER NOT NULL        -- SharingPolicy: 1 crossSignedOrIdentityless, 2 crossSignedOnly, 3 verifiedUsersOnly, 4 allDevices (version 12)
) STRICT;

CREATE TABLE sharing_policy_room (       -- one room's override of it (1.18); no row: the room inherits the account's
  room_nid       INTEGER PRIMARY KEY,
  policy         INTEGER NOT NULL        -- SharingPolicy
) STRICT;

CREATE TABLE private_key (
  usage          INTEGER PRIMARY KEY,    -- PrivateKeyUsage: 1 master, 2 selfSigning, 3 userSigning, 4 backupDecryption
  secret         BLOB    NOT NULL,       -- sealed
  public_key     BLOB    NOT NULL,       -- derived public key, compared with the published one
  source         INTEGER NOT NULL        -- KeySource: 1 generatedHere, 2 secretStorage, 3 secretShare, 4 userEntry
) STRICT;

CREATE TABLE outbound_megolm (
  room_nid       INTEGER PRIMARY KEY,    -- at most one active session per room
  session_id     TEXT    NOT NULL UNIQUE,
  state          BLOB    NOT NULL,       -- sealed MegolmOutboundState
  initial_key    BLOB    NOT NULL,       -- sealed session key at index 0 (late shares, own inbound copy)
  created_at     INTEGER NOT NULL,       -- ServerInstant ms
  messages       INTEGER NOT NULL,
  rotation       BLOB    NOT NULL,       -- RotationSettings snapshot from m.room.encryption
  retirement     INTEGER NOT NULL,       -- SessionRetirement: 1 active, 2 retiring (a 1.19 trigger fired, including a boot-session
                                         --   change, 1.7; replaced at the next prepareShares; encrypt refuses it)
  shared_history INTEGER NOT NULL,       -- SharedHistory: 1 notShared, 2 shared
  row_version    INTEGER NOT NULL
) STRICT;

CREATE TABLE key_share (                 -- the key-distribution outbox (C39)
  session_id     TEXT    NOT NULL,
  user_nid       INTEGER NOT NULL,
  device_id      TEXT    NOT NULL,
  state          INTEGER NOT NULL,       -- ShareState: 1 pending, 2 encrypted, 3 sent, 4 withheld (final), 5 withheldRetrying (m.no_olm notice sent, share follows)
  from_index     INTEGER NOT NULL,       -- first message index this device is entitled to
  batch_id       BLOB,                   -- to-device intent carrying the ciphertext (states 2, 3) or notice (4)
  withheld_code  TEXT,                   -- WithheldCode raw value (state 4)
  PRIMARY KEY (session_id, user_nid, device_id),
  CHECK ((state IN (2, 3)) = (batch_id IS NOT NULL AND withheld_code IS NULL)),
  CHECK ((state IN (4, 5)) = (withheld_code IS NOT NULL))
) STRICT, WITHOUT ROWID;
CREATE INDEX key_share_open ON key_share (state, session_id);
CREATE INDEX key_share_by_user ON key_share (user_nid, state);   -- a user's refused shares, for the catch-up (1.18), version 12

CREATE TABLE share_catch_up (            -- users whose refused devices may qualify now (1.18), version 12
  user_nid       INTEGER PRIMARY KEY,
  marked_seq     INTEGER NOT NULL        -- the commit that marked it: the oldest mark is worked first
) STRICT;

CREATE TABLE retired_outbound (          -- a replaced session some device is still owed (1.19), version 10
  session_id     TEXT    PRIMARY KEY,
  room_nid       INTEGER NOT NULL,
  state          BLOB    NOT NULL,       -- sealed MegolmOutboundState at the replacement (its signing key)
  initial_key    BLOB    NOT NULL,       -- sealed session key at index 0, which late shares advance
  created_at     INTEGER NOT NULL,
  messages       INTEGER NOT NULL,
  rotation       BLOB    NOT NULL,
  shared_history INTEGER NOT NULL,
  retired_at     INTEGER NOT NULL        -- ServerInstant ms; discarded undelivered a week later
) STRICT;
CREATE INDEX retired_outbound_by_room ON retired_outbound (room_nid);

CREATE TABLE withheld_share (            -- every device a session's key was withheld from, kept after rotation (1.18), version 7
  session_id     TEXT    NOT NULL,       -- written with the withheld key_share row; removed when a late share covers its from_index, else readable_from is set
  user_nid       INTEGER NOT NULL,       -- never removed at rotation: a sent message's menu names who cannot read it
  device_id      TEXT    NOT NULL,       -- (UnreadableDevicesRead); it holds no key and no message
  withheld_code  TEXT    NOT NULL,       -- WithheldCode raw value; device_id '' is every device of a deferred recipient (1.17)
  from_index     INTEGER NOT NULL DEFAULT 0, -- first message index the device was entitled to (version 8)
  reason         INTEGER NOT NULL DEFAULT 0, -- KeyRefusalReason, decided when withheld; 0 marks a version 7 row (version 8); 7 listedWrongly (version 14)
  readable_from  INTEGER,                -- index from which the device got the key later (a late share); NULL while none (version 8);
                                         -- a device refused as unverified that qualifies later is shared from its from_index (1.18's rule), so its row goes
  PRIMARY KEY (session_id, user_nid, device_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE wrong_listing (             -- devices a user's last answered query listed and Fabric refused (1.14), version 14
  user_nid       INTEGER NOT NULL,
  device_id      TEXT    NOT NULL,       -- the device ID the server listed it under
  reason         INTEGER NOT NULL,       -- ListingRefusal: why the listing was refused
  PRIMARY KEY (user_nid, device_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE deferred_recipient (        -- users with no device list when the bounded wait expired; notified with m.no_olm to all devices (1.17)
  session_id     TEXT    NOT NULL,
  user_nid       INTEGER NOT NULL,
  from_index     INTEGER NOT NULL,       -- first message index the user is entitled to
  PRIMARY KEY (session_id, user_nid)
) STRICT, WITHOUT ROWID;

CREATE TABLE inbound_megolm (
  session_nid     INTEGER PRIMARY KEY,   -- internal, never reused; keys megolm_index_use
  session_id      TEXT    NOT NULL UNIQUE,
  room_nid        INTEGER NOT NULL,
  sender_curve    BLOB    NOT NULL,      -- creator device identity key
  sender_user_nid INTEGER NOT NULL,      -- owner of the creator device as established by the delivering channel
  claimed_ed25519 BLOB    NOT NULL,
  signing_key     BLOB    NOT NULL,      -- Megolm session Ed25519 key
  first_index     INTEGER NOT NULL,
  ratchet         BLOB    NOT NULL,      -- sealed ratchet at first_index
  capability      INTEGER NOT NULL,      -- SessionProvenance code of the copy that gave first_index
  provenance      INTEGER NOT NULL,      -- best SessionProvenance seen (authenticity), upgraded only by a connecting direct key
  provenance_ref  BLOB    NOT NULL,      -- encoded provenance payload (device, forwarder, backup version, inviter)
  shared_history  INTEGER NOT NULL,
  backed_up_gen   INTEGER,               -- backup generation holding this copy; NULL never uploaded (1.27)
  row_version     INTEGER NOT NULL
) STRICT;
CREATE INDEX inbound_megolm_by_room ON inbound_megolm (room_nid);
CREATE INDEX inbound_megolm_by_backup ON inbound_megolm (backed_up_gen);

CREATE TABLE megolm_index_use (          -- replay guard (C41, V5); never references event_ref (DC 16)
  session_nid    INTEGER NOT NULL,       -- inbound_megolm.session_nid
  message_index  INTEGER NOT NULL,
  event_digest   BLOB    NOT NULL,       -- first 8 bytes of SHA-256 over the event ID
  PRIMARY KEY (session_nid, message_index)
) STRICT, WITHOUT ROWID;

CREATE TABLE decrypted_event (
  event_nid       INTEGER PRIMARY KEY,
  room_nid        INTEGER NOT NULL,
  session_id      TEXT    NOT NULL,
  message_index   INTEGER NOT NULL,
  payload         BLOB    NOT NULL,      -- sealed DecryptedPayload: {type, content} exactly as decrypted, m.relates_to removed (S7)
  sender_evidence BLOB    NOT NULL,      -- device keys of the sending device at decryption (sender_device_keys or device row)
  decrypted_seq   INTEGER NOT NULL
) STRICT;
CREATE INDEX decrypted_event_by_session ON decrypted_event (session_id);

CREATE TABLE undecryptable (
  event_nid      INTEGER PRIMARY KEY,
  room_nid       INTEGER NOT NULL,
  session_id     TEXT,                   -- NULL only when the event names no session (unsupported algorithm)
  sender_nid     INTEGER NOT NULL,
  reason         INTEGER NOT NULL,       -- UndecryptableReason code (1.20)
  reason_detail  BLOB,                   -- encoded case payload (withheld code, first known index, ...)
  priority       INTEGER NOT NULL,       -- RedecryptPriority: 1 focused, 2 summary, 3 notifyCandidate, 4 background
  first_seq      INTEGER NOT NULL
) STRICT;
CREATE INDEX undecryptable_by_session ON undecryptable (session_id);

CREATE TABLE withheld_notice (          -- read only for the events of its sender (1.16, 1.20), version 11
  session_id     TEXT    NOT NULL,
  sender_nid     INTEGER NOT NULL,       -- the to-device sender, as the server attaches it
  via            INTEGER NOT NULL,       -- 1 in clear or over another device's Olm channel, 2 over the channel of the device the notice's sender_key names
  code           TEXT    NOT NULL,       -- WithheldCode raw value
  received_seq   INTEGER NOT NULL,
  PRIMARY KEY (session_id, sender_nid, via)
) STRICT, WITHOUT ROWID;

CREATE TABLE key_request (               -- outgoing m.room_key_request
  session_id     TEXT    PRIMARY KEY,    -- one request per session (dedupe)
  request_id     TEXT    NOT NULL UNIQUE,
  room_nid       INTEGER NOT NULL,
  state          INTEGER NOT NULL,       -- RequestState: 1 pending, 2 sent, 3 fulfilled, 4 cancelled
  intent_id      BLOB,
  asks           INTEGER NOT NULL DEFAULT 0, -- times the ask-again timer asked again (1.22), at most 3; version 13
  asked_at       INTEGER                 -- homeserver ms: first seen settled or last asked again; NULL until the timer saw it
) STRICT, WITHOUT ROWID;

CREATE TABLE incoming_request (          -- m.room_key_request and m.secret.request from own devices
  requester      TEXT    NOT NULL,       -- requesting device ID
  request_id     TEXT    NOT NULL,
  kind           INTEGER NOT NULL,       -- IncomingRequestKind: 1 roomKey, 2 secret
  subject        BLOB    NOT NULL,       -- session ID or secret name
  state          INTEGER NOT NULL,       -- IncomingState: 1 open, 2 answered, 3 refused, 4 cancelled, 5 answering, 6 undelivered
  answer_batch   BLOB,                   -- the to-device intent carrying the answer while answering (version 16)
  PRIMARY KEY (requester, request_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE secret_request (            -- outgoing m.secret.request; upsert by name (C68)
  secret_name    TEXT    PRIMARY KEY,
  request_id     TEXT    NOT NULL UNIQUE,
  state          INTEGER NOT NULL,       -- RequestState
  targets        BLOB    NOT NULL,       -- encoded device IDs asked
  intent_id      BLOB
) STRICT, WITHOUT ROWID;

CREATE TABLE verification_flow (
  flow_id        TEXT    PRIMARY KEY,    -- transaction_id or request event ID
  transport      INTEGER NOT NULL,       -- FlowTransport: 1 toDevice, 2 inRoom(room_nid in detail)
  peer_user_nid  INTEGER NOT NULL,
  peer_device    TEXT,                   -- NULL until a device answers (to-device fan-out)
  role           INTEGER NOT NULL,       -- FlowRole: 1 initiator, 2 responder
  phase          BLOB    NOT NULL,       -- sealed encoded VerificationState (includes ephemeral SAS key) and startedAt, the ServerInstant the flow began (CR-W7-25)
  pinned_keys    BLOB    NOT NULL,       -- keys fixed at the start (spec "fix the keys being verified")
  expires_at     INTEGER NOT NULL,       -- ServerInstant ms (S9)
  outcome        INTEGER,                -- VerificationResult code once terminal
  outcome_detail BLOB
) STRICT, WITHOUT ROWID;

CREATE TABLE backup_state (
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  version        TEXT,                   -- current server version as last read; NULL when the server has none
  read_state     INTEGER NOT NULL,       -- BackupReadState: 1 neverRead, 2 known, 3 confirmedAbsent, 4 unusable (v15)
  auth_data      BLOB,                   -- raw auth_data of `version`
  trust          INTEGER NOT NULL,       -- BackupTrust code (1.27)
  generation     INTEGER NOT NULL,       -- BackupGeneration: +1 whenever the version we upload to changes (O(1) reset)
  preference     INTEGER NOT NULL,       -- BackupPreference from m.key_backup: 1 unset, 2 enabled, 3 disabled
  CHECK ((read_state = 2) = (version IS NOT NULL AND auth_data IS NOT NULL))
) STRICT;

CREATE TABLE restore_progress (           -- resumable full download (1.27)
  version        TEXT    NOT NULL,
  room_nid       INTEGER NOT NULL,
  state          INTEGER NOT NULL,       -- RestoreRoomState: 1 pending, 2 done, 3 failed
  imported       INTEGER NOT NULL,
  rejected       INTEGER NOT NULL,
  PRIMARY KEY (version, room_nid)
) STRICT, WITHOUT ROWID;

CREATE TABLE backup_held_copy (           -- a backup copy whose owner is not known yet (1.27), version 4
  session_id     TEXT    NOT NULL,
  version        TEXT    NOT NULL,
  room_nid       INTEGER NOT NULL,
  data           BLOB    NOT NULL,       -- the server's KeyBackupData JSON, session_data still encrypted to the backup key
  PRIMARY KEY (session_id, version)
) STRICT, WITHOUT ROWID;

CREATE TABLE backup_fetch_asked (         -- sessions an on-demand fetch was started for, once per version (1.27)
  session_id     TEXT    NOT NULL,
  version        TEXT    NOT NULL,
  PRIMARY KEY (session_id, version)
) STRICT, WITHOUT ROWID;

CREATE TABLE backup_keys_mark (           -- the backup's etag and count as the last version read saw them (1.27), version 6
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  version        TEXT    NOT NULL,       -- the version the read answered
  etag           TEXT    NOT NULL,
  key_count      INTEGER NOT NULL
) STRICT;

CREATE TABLE import_held_copy (           -- an imported session whose owner is not known yet (1.31), version 5
  session_id      TEXT    PRIMARY KEY,
  room_nid        INTEGER NOT NULL,
  sender_curve    BLOB    NOT NULL,      -- the creating device's keys as the file names them
  claimed_ed25519 BLOB    NOT NULL,
  first_index     INTEGER NOT NULL,      -- a later import keeps the copy that starts earlier
  shared_history  INTEGER NOT NULL,
  ratchet         BLOB    NOT NULL       -- sealed MegolmInboundState
) STRICT, WITHOUT ROWID;

CREATE TABLE identity_operation (        -- journal (1.28)
  operation_id   BLOB    PRIMARY KEY,    -- equals the intent ID
  kind           INTEGER NOT NULL,       -- IdentityOperationKind
  step           INTEGER NOT NULL,       -- step code of that kind
  material       BLOB    NOT NULL,       -- sealed generated keys and pending secrets
  keys_at_risk   INTEGER,                -- the server's key count a consentRequired end names; NULL otherwise (1.27)
  CHECK ((step = 1013) = (keys_at_risk IS NOT NULL))
) STRICT, WITHOUT ROWID;

CREATE TABLE pending_bundle (            -- history sharing receive side (1.30)
  room_nid       INTEGER NOT NULL,
  inviter_nid    INTEGER NOT NULL,
  file           BLOB    NOT NULL,       -- EncryptedFile bytes as file_form says
  received_at    INTEGER NOT NULL,       -- ServerInstant ms
  state          INTEGER NOT NULL,       -- BundleState: 1 stored, 2 importing, 3 imported, 4 expired
  file_form      INTEGER NOT NULL DEFAULT 1, -- 1 clear (written before e2ee 15), 2 sealed for its row, 3 discarded (empty)
  PRIMARY KEY (room_nid, inviter_nid)
) STRICT, WITHOUT ROWID;

CREATE TABLE retired_salvage (           -- e2ee.salvageRetired's progress per retired store of the user (1.11)
  source_key     TEXT    PRIMARY KEY,    -- AccountKey of the retired store
  after_session  INTEGER NOT NULL,       -- the source's last inbound_megolm.session_nid merged; 0 before the first chunk
  state          INTEGER NOT NULL,       -- SalvageState: 1 running, 2 done, 3 unreadable (done with nothing more to read)
  merged         INTEGER NOT NULL        -- sessions the merge stored or improved, for the log
) STRICT, WITHOUT ROWID;

CREATE TABLE redecrypt_mark (            -- deferred re-decryption work marks (backbone 2.3)
  session_id     TEXT    PRIMARY KEY,
  priority       INTEGER NOT NULL,
  marked_seq     INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
CREATE INDEX redecrypt_mark_order ON redecrypt_mark (priority, marked_seq);
```

The registry (`registry.sqlite`, multi-writer compare-and-set, backbone 3.1)
belongs to FabricAccount:

```sql
CREATE TABLE account (
  account_key    TEXT    PRIMARY KEY,    -- AccountKey (backbone 3.1)
  user_id        TEXT    NOT NULL,
  device_id      TEXT    NOT NULL,
  homeserver     TEXT    NOT NULL,       -- validated base URL
  stage          INTEGER NOT NULL,       -- AccountStage code (1.8)
  stage_detail   BLOB,                   -- encoded payload of the stage case; a guest's logout steps use their own one-byte
                                         --   codes 5 to 8, which builds before guests decode as unknown (1.11)
  stage_seq      INTEGER NOT NULL,       -- +1 per transition; every UPDATE is WHERE stage_seq = expected
  ordinal        INTEGER NOT NULL,       -- display order
  access         INTEGER NOT NULL DEFAULT 1, -- AccountAccess: 1 member, 2 guest (1.36); added by a migration step, so older rows are members
  replaces       TEXT,                   -- AccountKey of the guest this row's device replaces (an upgrade onto another device,
                                         --   or a member sign-in of the guest's user, 1.9, 1.36): the row becomes active only
                                         --   in a compare-and-set after which that guest is in no ownable stage; NULL otherwise
  sign_in        INTEGER NOT NULL DEFAULT 1 -- SignInMethod: 1 not recorded, 2 password (a password login or a registration),
                                         --   3 without a password (a login token, single sign-on, OAuth, a guest); written
                                         --   with the row, 2 by the guest upgrade's access compare-and-set (1.36), and the
                                         --   method of a re-authentication in its softLoggedOut -> active compare-and-set
                                         --   (1.11), which may sign in another way than the row's first sign-in; Change
                                         --   Password asks for the current password unless it is 3 (DESIGN 3.24.2); added by
                                         --   a migration step, so older rows are not recorded until Settings learns 3 from a
                                         --   server whose GET /login offers no password (AccountRegistry.recordSignIn)
) STRICT;

CREATE TABLE pending_server_logout (     -- server logout after the local wipe (1.11)
  account_key    TEXT    PRIMARY KEY,
  homeserver     TEXT    NOT NULL,
  auth_api       INTEGER NOT NULL,
  attempts       INTEGER NOT NULL,
  last_failure   TEXT,                   -- FailureClass case name
  begun_at       INTEGER                 -- Mac clock ms of the sign-out (registry v4); NULL in a row an older build
                                         --   wrote, set at its first failed attempt, from which its 30 days count
) STRICT;

CREATE TABLE server_logout_notice (      -- what Settings says about a server sign-out until dismissed (1.11, v4)
  account_key    TEXT    PRIMARY KEY,
  user_id        TEXT    NOT NULL,
  kind           INTEGER NOT NULL        -- SignOutNoticeKind: 1 gave up, 2 could not try, 3 not from this Mac
) STRICT;

CREATE TABLE pending_guest_leave (       -- a removed guest's rooms to leave after the local wipe (1.11, 1.36);
  account_key    TEXT    NOT NULL,       --   added by the same migration step as account.access
  room_id        TEXT    NOT NULL,       -- a room the guest had joined or was invited to
  PRIMARY KEY (account_key, room_id)
) STRICT;

-- module account_lock (v1, CR-W12-72): the lock the server last put on an account (1.11)
CREATE TABLE account_lock (
  account_key    TEXT    PRIMARY KEY,    -- a registry row's AccountKey; removed with the row
  reason         TEXT                    -- the error's `error` text; NULL when the server gave none
) STRICT;
```

### 1.6 Secrets custody: the Keychain and the sealing key

Without a provisioning profile Fabric cannot use the data-protection keychain
(v1 fact, backbone 0.3): items live in the file-based login keychain under
ACLs, `ThisDeviceOnly` has no meaning, and items move with Migration
Assistant. K2 to K13 refine what that means (K1, K4, K8 and K9 are superseded and listed in the appendix).

What lives where:

| Secret | Location | Why |
|--------|----------|-----|
| Store sealing key (32 bytes, per account) | Keychain item, service `<bundle id>.account`, account `<AccountKey>` | The only secret the store cannot hold itself. |
| Access and refresh tokens, OAuth session | `credentials` row, sealed | Credentials live and die with the store (Law 10); rotation is a fenced transaction (1.10). |
| Olm identity keys, Olm sessions, Megolm sessions, private cross-signing and backup keys | `e2ee` tables, sealed | Same unit as the device identity. |
| Credentials needed for server logout after the local wipe | Keychain item, service `<bundle id>.logout`, account `<AccountKey>` | Exists only between wipe and server logout (1.11). |
| Secret-storage key | Never persisted; held sealed in `identity_operation.material` only while an operation needs it | Limits blast radius; the held secrets themselves are already local. |

Item value layout (binary, versioned): `version (1) ‖ store_id (16) ‖
sealing key (32) ‖ watermark (8, big-endian)`. The watermark is the mirror of
`identity_binding.watermark` (1.7). The store keeps
`identity_binding.key_check` so a wrong key is recognised without trying to
unseal rows (C6's bad-MAC boot loops cannot start).

```swift
/// The one Keychain gateway; every call runs on its dedicated thread (K2) and returns typed results.
/// Writes are split into capabilities so that the agent can maintain but never create or replace a
/// sealing key (C6, attack R1-B8).
package actor KeyCustodian: SealingKeyProvider {
    /// Reads the sealing key of one account; never collapses unavailable into absent (backbone 5.3).
    package func readSealingKey(_ account: AccountKey, deadline: KeychainDeadline) async -> CustodyRead
    /// The maintenance capability every process gets (app and agent).
    package var maintainer: SealingKeyMaintainer { get }
}

/// Creates sealing keys. Constructible only by `LoginFlows` (app only; lint L5 allowlist), so no other
/// code path, and no code in the agent, can create or replace a sealing key.
package struct SealingKeyCreator: Sendable {
    /// Creates the item for a new store. Fails on errSecDuplicateItem instead of overwriting.
    package func createSealingKey(_ account: AccountKey, storeId: StoreId) async throws(CustodyFailure) -> SealingKey
    /// Deletes the item of a creation whose creation transaction never committed, after its store files are gone
    /// (`AccountCreation.undo`, 1.9; W12.5): the item protects nothing sealed, so no consent is asked (backbone 5.4).
    /// Refuses unless every store file of the account is known absent (`ENOENT`; any other error counts as present,
    /// 1.9), so it can never take a store's key away.
    package func abandon(_ account: AccountKey) async throws(CustodyFailure)
}

/// Maintains existing items; held by app and agent.
package struct SealingKeyMaintainer: Sendable {
    /// Rewrites the watermark field with a value the store has already committed; monotonic (writes only when larger
    /// than the stored value). Called only by the owner's lease-scoped `CustodyMirror` (1.7), which finishes its
    /// in-flight write before the writer closes, so two processes never write the mirror at once.
    package func recordWatermark(_ watermark: CustodyWatermark, for account: AccountKey) async throws(CustodyFailure)
    /// Writes the pending-logout item (`savingServerLogout`, 1.11).
    package func savePendingLogout(_ record: PendingLogoutRecord, for account: AccountKey) async throws(CustodyFailure)
    /// Deletes the sealing-key item; only the logout journal (consent recorded at `stoppingOwners`) and the
    /// consent-gated cleanup call it. A failure (`unavailable`, `-25244`) leaves the journal step pending for
    /// the app, which completes it; nothing else depends on the deletion.
    package func deleteSealingKey(_ account: AccountKey, consent: DestructiveConsent) async throws(CustodyFailure)
}

/// The outcome of reading an account's sealing key.
package enum CustodyRead: Sendable {
    /// The item exists, embeds this store's ID and matches the store's key check.
    case matched(SealingKey, keychainWatermark: CustodyWatermark)
    /// The item exists but belongs to another store or fails the key check (K5 overwrite, copied data).
    case mismatched(MismatchKind)
    /// The keychain answered that no item exists (errSecItemNotFound only).
    case absent
    /// The keychain could not answer now: locked, dialog pending past the deadline, denied, missing keychain file.
    case unavailable(Unavailability)
}

/// How long a caller waits for an answer before treating the read as pending user interaction.
package enum KeychainDeadline: Sendable, Equatable {
    /// The agent and background paths: 2 s, then `.unavailable(.interactionRequired)`; the call stays outstanding.
    case background
    /// The app's launch path: 50 ms before placeholders (backbone 6.2); the call stays outstanding.
    case launch
    /// A user-initiated "Allow access" action: wait for the user's answer.
    case userInitiated
}
```

OSStatus classification (one table, used by every call):

| OSStatus | Meaning | `CustodyRead` |
|----------|---------|---------------|
| `errSecSuccess` | item returned | `matched` or `mismatched` after the store-ID and key-check comparison |
| `errSecItemNotFound` (-25300) | the keychain searched and found nothing | `absent` |
| deadline passed (call still blocked on the ACL dialog, K2) | user interaction pending | `unavailable(.interactionRequired)` |
| `errSecInteractionNotAllowed` (-25308) | no UI session (for example before login completes) | `unavailable(.interactionRequired)` |
| `errSecAuthFailed` (-25293), `errSecUserCanceled` (-128) | the user denied the dialog or cancelled an unlock | `unavailable(.denied)` |
| `errSecNoSuchKeychain` (-25294), `errSecNoDefaultKeychain` (-25307), `errSecNotAvailable` (-25291) | keychain file or service missing | `unavailable(.transient(code))` |
| anything else | | `unavailable(.transient(code))` |

Rules:

- At most one outstanding call per item. Later readers await the same
  result; a blocked dialog therefore never stacks threads or dialogs.
- `unavailable` never writes the Keychain or the store. The account shows
  `waitingForKey(reason)`; retries happen on `NSWorkspace` session unlock and
  wake (PN's `SystemEvents`), on the user's "Allow access" action, and when
  the outstanding call returns. There is no timer loop.
- `absent` with a present store is `keyMissing`: the store is never written
  or deleted. The UI offers "Retry" and "Sign in as a new session" (1.7).
- `mismatched` is treated like `absent` (the original key is gone) and is
  never overwritten.
- `createSealingKey` runs before the store exists (C29: key before database)
  and refuses to overwrite.

Agent access without user presence. There is one bundle and one executable:
the agent is the same `Contents/MacOS/Fabric` started by launchd with the
argument that selects the headless role (PN 1.2, K12; backbone F23 and 1.4). `scripts/bundle.sh`
(ES 1.12) signs it with the owner's Apple Development certificate (Personal
Team, issued through Xcode, private key in the login keychain), whose
designated requirement names the bundle identifier and Apple's anchor and
contains no per-build hash (K11). Both roles therefore have one code identity:
an item the UI role created with plain `SecItemAdd` is read and updated by the
headless role with no dialog, after every rebuild and re-sign (K12; read and
update are re-checked unattended in wave 0: PN-P5 and
`headlessRoleUpdatesAppKeychainItemSilently`, PLAN W0.7). Nothing in
the design depends on two identities agreeing, so no shared-identifier rule
exists any more.

Signing rules that follow:

- Real bundles (development and release channels, the `gui` and `platform`
  suites) are signed only with an Apple Development or later Apple-issued
  identity; `bundle.sh` refuses to finish when `codesign -dr -` lacks
  `anchor apple generic` or contains a `cdhash` (ES 1.12). A self-signed
  identity is refused outright: it breaks both notifications and Keychain
  writes (K10).
- Ad-hoc signing is allowed only for unit-test bundles whose secret store is
  `EphemeralSecretStore`; they never touch the login keychain (an ad-hoc build
  would raise an "Always Allow" dialog on every rebuild, K2; superseded K1).
- Changing the certificate (yearly renewal, another Apple ID) can change the
  designated requirement. The first read by the UI role then raises one
  Keychain dialog, which the launch path reports as
  `unavailable(.interactionRequired)` after 50 ms and the "Allow access" action
  answers (`KeychainDeadline.userInitiated`); the headless role reports
  `interactionRequired` after 2 s and PN posts the "Fabric needs permission to
  read its key" notice. After "Always Allow" both roles read silently again,
  because they are one identity. This is the only remaining dialog path, and it
  never writes or deletes anything (1.6 rules).

### 1.7 Identity binding, custody check and the identity gate

A store, its sealing key, its credentials and its Olm identity are one unit
(Law 10). `StoreCustody.check` runs in every process before a store is read
with the key, and again by the owner before the lease's first crypto write.
It reads the Keychain item first and the store's `identity_binding` second:
the owner commits a watermark to the store before it mirrors that value into
the Keychain, so a store read that follows a Keychain read can never be behind
it unless the store really is older. A `rolledBack(.keychainAhead)` outcome is
acted on only after one repeat of both reads in the same order agrees (attack
R1-IC-11).

```swift
/// What a process may do with an account's store after the custody check.
package enum CustodyVerdict: Sendable, Equatable {
    /// Bound, current and on this Mac: readable, and writable by the owner.
    case usable(BoundIdentity)
    /// The key cannot be read now; nothing is written.
    case waitingForKey(Unavailability)
    /// The key is gone; the store is kept untouched until the user chooses (never automatic).
    case keyMissing(KeyLoss)
    /// The store must never be used for crypto again; it stays readable for history and is kept.
    case retired(RetirementReason)
}

/// Why a store is retired; set in the registry, never in the store, so the store stays byte-identical.
package enum RetirementReason: Sendable, Equatable {
    /// `identity_binding.host_uuid` differs from this Mac (copied by Migration Assistant, disk clone, sync folder).
    case copiedFromAnotherMac
    /// The store's custody watermark is behind the Keychain mirror or the server marker (restored older copy).
    case rolledBack(RollbackEvidence)
    /// The server destroyed the device (soft_logout false, invalid_grant, or the device disappeared).
    case deviceRevoked(RevocationEvidence)
    /// The user chose "Sign in as a new session" from `keyMissing`.
    case sealingKeyLost
    /// The store directory is gone while the registry or the Keychain still names the account.
    case storeMissing
    /// A rollback marker for this device names another store ID.
    case storeIdentityConflict
}

/// A monotonic count of transactions that advanced outbound crypto state (FabricAccount; persisted as an integer).
package struct CustodyWatermark: Sendable, Hashable, Comparable {
    /// The count; starts at 0 when the store is created and never decreases.
    package let value: UInt64
    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
}
```

| Store dir | Keychain item | Host UUID | Watermarks | Verdict |
|-----------|---------------|-----------|------------|---------|
| absent | absent | | | no session: a registry row still in `active` moves to `retired(.storeMissing)` and the user signs in as a new device (C9); the old device is offered for removal (1.12) |
| absent | present | | | registry stage `creating`: an interrupted creation, the item protected nothing and is deleted (1.9). Any other stage: orphan item, `retired(.storeMissing)`; no store is ever created for that device ID; the item is listed under "Old session data" for consent-gated removal |
| present | unavailable | | | `waitingForKey` |
| present | absent or mismatched | | | `keyMissing` |
| present | matched | differs | | `retired(.copiedFromAnotherMac)` |
| present | matched | equal | store < Keychain | `retired(.rolledBack(.keychainAhead))` |
| present | matched | equal | store ≥ Keychain | `usable`; the owner then runs the identity gate when the boot session changed |

**The custody watermark (rollback detection without rotation).** What a
rolled-back store endangers is outbound: a Megolm index, an Olm sending chain
or a one-time key ID used again. Every transaction that advances outbound
crypto state (Megolm encryption and outbound session creation, Olm encryption
including key shares, forwards, secret sends and verification messages,
one-time and fallback key generation) increments `identity_binding.watermark`
in the same transaction. The increment is part of the `CryptoState/`
repository writes for `outbound_megolm`, `olm_session` (sending) and `prekey`,
so no code path can advance that state without it (E1, E3). Every such output
records the watermark of the transaction that produced it, and its remote step
(the room-event PUT, the to-device PUT, the key upload) first awaits
`CustodyMirror.ensure(atLeast:)`: the owner's lease-scoped mirror writes the
value into the Keychain item (`SealingKeyMaintainer.recordWatermark`),
coalescing concurrent outputs into one write and normally finishing before the
request is built (it is started by the post-commit hook, DC 15). So nothing an
outbound crypto step produced leaves the process before the Keychain records
that the store reached that point.

Consequences, by construction:

- A copy of the store directory restored on the same Mac, with or without a
  reboot in between (a backup tool, Finder, a sync folder), is behind the
  Keychain mirror as soon as any outbound crypto output left the process after
  the copy was taken, and is retired before any Olm or Megolm use (attack
  R2-INTEGRITY-03). If nothing outbound left the process after the copy, the
  restored store can reuse nothing: its sessions, chains and key counter are
  exactly what the server and peers last saw.
- Handovers, relaunches and agent restarts cost no rotation and no request:
  the mirror is written by whichever process owns, and ownership serialises
  the writers (the yielding owner's `CustodyMirror` finishes its write before
  the writer closes, backbone 3.3; a killed owner writes nothing after death).
- If the mirror cannot be written (`unavailable`: a locked keychain), no
  outbound output is produced: a step that would freeze one (Megolm or Olm
  encryption, one-time key generation) counts as a step whose remote step
  cannot be issued at once, so the engine does not schedule it (backbone 4.4,
  freezing just in time), and nothing is frozen that the user could still
  cancel or edit. The mirror's state is part of that readiness check
  (`CustodyMirror.state`: `writable`, or `unavailable(Unavailability)` from the
  last failed write until the next success). An output frozen in the instant
  before the Keychain locked
  waits in its remote step for `ensure(atLeast:)`. Both are readiness waits
  (backbone 4.4: nothing is written, whichever owner resumes the step repeats
  the wait; an outgoing message shows `waiting(.custodyMirrorWritable)`, DC
  12.4), never parks: no user action is needed, and they resume on session
  unlock, wake or the next successful write (attack R3-INTEGRITY-11). Sync,
  decryption and notifications continue.

**The identity gate (restores of both store and Keychain).** A revert of a
volume snapshot restores the Keychain together with the store, so the local
comparison cannot see it. The server holds a per-device marker in account
data, `app.fabric.rollback_marker.<device_id>` = `{store_id, watermark, v: 1}`.

```swift
/// Whether outbound crypto may run in this boot session.
package enum IdentityGateState: Sendable, Equatable {
    /// The boot session changed; the server marker is not yet checked.
    case pending
    /// The server marker was checked and advanced in this boot session.
    case confirmed
}
```

At an ownership acquisition whose boot session (`kern.bootsessionuuid`,
backbone F20, read through the `HostIdentity` island) differs from
`identity_binding.boot_session`, and at nothing else, the owner's first EI
transaction (backbone 3.2 step 5) records `boot_session = current`, sets
`gate = pending`, marks every `outbound_megolm` row `retiring`, advances
`olm_account.next_key_counter` to the next multiple of 2^32, and creates an
`e2ee.confirmIdentity` intent (mustSucceed, lane `.serial(.identityGate)`, an
`automatic` lane that admits only kinds that never park on the user, backbone
4.3 and lint L13). The intent edits the marker through DC's shared-document
algorithm with the typed patch `advanceMarker(storeId, watermark)` (DC 13.3),
whose precondition is evaluated in `merge` against the latest copy: a marker
naming another `store_id` retires the store (`storeIdentityConflict`), a
marker watermark above the store's retires it (`rolledBack(.serverAhead)`),
otherwise the marker is written with the store's current watermark and the
gate becomes `confirmed` (marking `trust` at `.account`). Because the
precondition lives in the patch, a resend after a lost response re-reads and
re-checks it (resumption `.rebaseFrom(.fetchLatest)`, attack R2-INTEGRITY-10's
audit). Acquisitions within the same boot session find `gate = confirmed` and
do nothing. There is no periodic gate.

The gate blocks outbound crypto only: Olm encryption, Megolm session creation
and encryption, one-time and fallback key generation and upload, signature
uploads, secret sends and key forwarding wait in their local step
(`awaitObservation` on `trust` at `.account`). Sync, to-device ingestion and
decryption run immediately, because a rolled-back receiver can still decrypt
and the dangerous effects of rollback are outbound (key and nonce reuse).
Notifications are therefore never delayed by the gate. Because the gate's
intent has a lane of its own, no parked intent (a dismissed UIA prompt for
"remove old devices" or a password change in `.serial(.accountSecurity)`) can
stand in front of it (attack R1-IC-02).

Residual window and its containment. A revert of both store and Keychain to a
snapshot taken after the last marker write is not detected. Every disk
snapshot revert needs a reboot, so the first acquisition after it is a
boot-session change, whose transaction marks every outbound Megolm session
`retiring`: a send prepared before the snapshot finds its session retiring and
`encrypt` throws `sessionReplaced` (1.17), so no Megolm index is used twice,
including by sends already past `prepareShares` (attacks R2-INTEGRITY-12,
R2-NOTIFICATIONS-12). The key-counter jump keeps new one-time key IDs clear of
any ID the discarded timeline uploaded (T1), so tuwunel never silently keeps a
public key whose private half the restored store lacks for a new ID. What
remains is exposure the revert itself recreated: Olm messages sent from a
rolled-back sending chain (peers reject them, V3, and repair the channel with
`m.dummy`; Fabric's repair path of 1.15 restores delivery) and one-time keys the
discarded timeline published (a peer's pre-key message on one fails as
`unknown one-time key` and the channel repair of 1.15 follows). A live virtual
machine snapshot revert restores memory, store and Keychain within the same
boot session; nothing local can distinguish it from the timeline it replaced,
so it is an accepted residual: its reused Megolm indices are visible to peers,
whose replay guards flag them (1.20), and the next boot-session change retires
every outbound session.

`accounts/` is excluded from Time Machine (backbone 3.1), so a Time Machine
restore never brings back an old store; it brings back an absent store with
a present Keychain item, which is the orphan-item row above.

A guest may not read or write account data (S12), so it has no server marker.
`identity_binding.gate_basis` records what the gate was confirmed with
(`serverMarker`, the default, or `localEvidence`). A guest's boot-session
transaction makes the same containment writes as above, then sets
`gate = confirmed` with basis `localEvidence` in the same transaction, with no
`e2ee.confirmIdentity` intent. The custody watermark and the host UUID still
apply; what a guest loses is the detection of a revert of both store and
Keychain, which the containment above covers as it covers the residual window.
A member owner that finds basis `localEvidence` (an upgraded guest) treats the
gate as pending in its first transaction whatever the boot session: it sets
`gate = pending` and ensures one `e2ee.confirmIdentity` intent, as a
boot-session change does (1.36). The transaction in which `e2ee.confirmIdentity`
confirms the gate (the marker read back) also writes `gate_basis =
serverMarker`; for a store that was always a member's this rewrites the
default. So the upgraded account's marker is written once, and from then on
its gate follows the boot-session rule alone: a later acquisition in the same
boot session finds `confirmed` with basis `serverMarker` and does nothing. A
kill before the confirmation leaves basis `localEvidence`, so the next
acquisition ensures the same intent again.

### 1.8 Account registry and lifecycle

```swift
/// The lifecycle of one account as every Fabric process sees it (registry `stage`).
package enum AccountStage: Sendable, Equatable {
    /// Login is creating the store (app only); the payload says how far it got.
    case creating(CreationStep)
    /// Signed in and usable when the custody check says so.
    case active
    /// The server asked for re-authentication on the same device (soft_logout true); everything is kept.
    case softLoggedOut(SoftLogoutCause)
    /// The store is never used for crypto again; kept for history until the user removes it.
    case retired(RetirementReason)
    /// The user chose to sign out; the journal step runs in whichever process holds it.
    case loggingOut(LogoutStep)
}

/// Steps of store creation after the token arrived.
package enum CreationStep: Sendable, Equatable {
    /// The sealing key item is being created.
    case creatingKey
    /// The store is being created and bound.
    case creatingStore
}

/// Steps of the logout journal (1.11).
package enum LogoutStep: Sendable, Equatable {
    /// Consent recorded; owners are asked to yield.
    case stoppingOwners
    /// Credentials copied to the pending-logout Keychain item.
    case savingServerLogout
    /// Local data is being removed.
    case wipingLocal
    /// Local data is gone; server logout is pending in `pending_server_logout`.
    case serverLogout
}
```

```
               login (app)                 custody ok
 (none) ──▶ creating(creatingKey) ──▶ creating(creatingStore) ──▶ active ◀──────────────┐
                 │ interrupted before the creation transaction (1.9): undone            │ re-auth, same device,
                 │   (row, item, store files: nothing sealed, no token, no user data)   │ continuity check passed
                 │ interrupted after it: finish ──▶ active                               │
                 │   (both at the next app launch at the latest; a store that cannot be  │
                 │   read is left as it is until it can)                                 │
 active ──▶ softLoggedOut ──────────────────────────────────────────────────────────────┘
 active ──▶ retired(reason)            (copied, rolled back, device revoked, key lost by choice)
 active | softLoggedOut | retired ──▶ loggingOut(stoppingOwners ▶ savingServerLogout ▶ wipingLocal ▶ serverLogout) ──▶ row deleted
```

Every transition is `UPDATE account SET stage = ?, stage_seq = stage_seq + 1
WHERE account_key = ? AND stage_seq = ?` and is followed by
`ProcessSignals.post(.accountsChanged)`. A process that loses the
compare-and-set re-reads and re-decides. No transition deletes data except
`wipingLocal`, which runs only after `DestructiveConsent`; undoing a creation
whose creation transaction never committed (1.9) removes only an item and
files that hold no data, which backbone 5.4 does not count as destruction.

Who may write which transition (PN 1.2.4 states the same rule):

| Transition | App | Agent |
|------------|-----|-------|
| create row, `creating(…)`, `creating → active`, `softLoggedOut → active` (re-authentication); removing a `creating` row whose creation transaction never committed, once its item and store files are gone (an undone creation, 1.9); both for a row an earlier process left `creating` (`CreationRecovery`, 1.9) | yes | never |
| `active → softLoggedOut`, `active → retired(reason)` from its own custody check or refresh verdict (while the store holds a `guest_upgrade` row, a definitive rejection is `softLoggedOut(.upgradeInterrupted)`, never `retired`, 1.10) | yes | yes |
| `→ loggingOut(.stoppingOwners)` (the user's confirmation), with a guest's `pending_guest_leave` rows in the same transaction (only when its store holds no `guest_upgrade` row, 1.11) | yes | never |
| `loggingOut` journal steps after `stoppingOwners` | yes | yes |
| access `guest → member`, with `softLoggedOut(.upgradeInterrupted) → active` in the same compare-and-set (upgrade step 5, 1.36) | yes | never |
| `active` or `softLoggedOut` → `retired(.replacedAtUpgrade)` (upgrade step 3, the server upgraded onto another device, or a member sign-in of the guest's user, 1.9), only in the compare-and-set that moves the row whose `replaces` names this guest from `creating(creatingStore)` to `active` after that row's creation transaction committed, and only while this row's access is still `guest`; `softLoggedOut(.upgradeInterrupted)` → `active` or `retired(.deviceRevoked)` when an attempt ends without an upgrade and `whoami` confirms or rejects the guest token (1.36) | yes | never |

`registry.sqlite` evolves additively (backbone 3.8): `AccountStage` decodes an
unknown code as `.unknown(code)`, which an older process treats as "not
loadable by this build" (`DeliveryProblem.agentOutdated`), never as corruption.

Each row also carries the account's access (`account.access`, `AccountAccess`:
`member` or `guest`, 1.36), which is orthogonal to the stage: a guest is
`active`, `softLoggedOut`, `retired` or `loggingOut` like any account. The
access is written with the row at creation and changes only from `guest` to
`member`, by the app, through the same compare-and-set
(`AccountRegistry.transitionAccess`) and `accountsChanged`. A row created
because a guest's upgrade landed on another device, or because the guest's
user signed in again as a member (1.9), records that guest in `replaces`.
Finishing its creation, at once or after a crash (the diagram's "interrupted
after it: finish"), is one compare-and-set over both rows: the new row
`creating(creatingStore) → active`, and the guest `active` or `softLoggedOut`
→ `retired(.replacedAtUpgrade)`, on the condition that the guest's row still
has access `guest`. A guest that is not ownable (`retired` for another
reason, which it keeps, `loggingOut`, or already deleted) is left as it is,
and only the new row changes; so is a former guest that became a member in
place meanwhile, which leaves two member rows of one user (1.36, residual
risks). Either way a guest and the row that replaces it are never
ownable together (1.36). The app
finishes such a row at the latest at its next launch (`CreationRecovery`,
1.9), so a guest that is never acquired again (retired by its custody check,
or removed) cannot leave the new device's tokens behind a `creating` row.

### 1.9 Login, discovery, registration and UIA

All flows run in the app before a store exists (backbone 4.1 exception); every
request goes through `RequestSender` (one coordinator, Law 13) with typed
errors per stage.

| Step | Operation | Failure handling |
|------|-----------|------------------|
| Discovery | `GET https://<hostname>/.well-known/matrix/client` (optional; the server name without its port, ES 1.4.3), then `GET /versions` against the candidate base URL; `GET /login` and `GET /auth_metadata` decide the available APIs. | Each step has its own `DiscoveryFailure` case; timeouts 30 s and cancellable; `.well-known` absence (404, or no HTTP answer) is not an error, while any other non-200 answer asks the user (spec `FAIL_PROMPT`); no host other than the homeserver, its declared identity server and auth issuer is contacted. |
| Password | `POST /login` with `m.login.password`, `refresh_token: true`, no `device_id` (the server allocates a fresh one; C9). Every legacy login asks for a refresh token (owner decision 11, CR-W4-14): the password and login-token sign-ins, SSO's login token, registration and both same-device re-logins of 1.11. A server that issues one (tuwunel then applies `access_token_ttl`, T3, ES E12) gets a pair the owner's `TokenRefresher` renews silently through `POST /refresh` like an OAuth pair (1.10); a lost refresh answer is replayed inside the reuse grace (`refresh_state = inFlight`, attack R1-P12). A server that issues none gives a token that ends with `soft_logout` and the same-device re-login of 1.11. The guest sign-in and the guest upgrade's requests (1.36) still ask for none. | `M_FORBIDDEN` wrong password (also a third-party identifier the server does not know; ES 1.4.3 lists the identifier forms the sheet sends); `M_USER_DEACTIVATED`; `M_USER_LOCKED`; transport failures never touch any existing account. |
| Legacy SSO | `GET /login/sso/redirect[/{idpId}]` through `WebAuthenticator` with the bundle-identifier callback `<bundle id>:/sso/callback?attempt=<id>` (the one scheme of OAuth and SSO, ES 1.4.3), where `<id>` is a fresh single-use identifier of the attempt (`sso_login.md` security considerations 1 and 2), then `POST /login` with `m.login.token`. | One exchange per attempt, only for a callback on the SSO path that carries the attempt's identifier once and one non-empty `loginToken`; any other callback (unsolicited, another attempt's, a replay after the exchange) is ignored and the sheet opens again, at most three times, then `callbackInvalid` (CR-W4-11). |
| OAuth 2.0 | `GET /auth_metadata` (persisted with the session for offline refresh, C58); dynamic client registration at the start of every authorisation flow (code grant, `prompt=create`, same-device re-authentication, device grant; the spec's "Clients MUST perform a new client registration at the start of each authorisation flow", so no `client_id` is cached across flows and the one of the flow is kept in the session's `OAuthSession`, CR-W4-11) with `response_types: ["code"]`, `grant_types: ["authorization_code", "refresh_token"]` and the custom-scheme redirect; authorisation code with PKCE S256, `state` single use, `response_mode=query`; scope `urn:matrix:client:api:* urn:matrix:client:device:<fresh 10-char ID>`; token exchange; `GET /account/whoami` for the user ID (when it fails, or names a device other than the scope's, the new tokens are revoked at the revocation endpoint before the failure is reported, as every discarded session is ended, 1.11). The device authorisation grant is used when no browser session can be presented. `prompt=create` for sign-up. | No `openid` scope and no local-clock token validation (auth report A6); typed `OAuthFailure` per stage. |
| Registration (legacy) | `POST /register` UIA flows: `m.login.registration_token` (with `GET .../validity`), `m.login.terms`, `m.login.email.identity` (`/register/email/requestToken`), `m.login.msisdn` (the number and its country, `/register/msisdn/requestToken` with a fresh `client_secret` and `send_attempt` 1, Resend Code with the same secret and the next attempt; the answer becomes a `ThreePidValidation` with its `submit_url`; the code the user types, a `ValidationCode` (not empty, at most 255 code points, sent exactly as typed), is posted as `{sid, client_secret, token}` to that `submit_url` through `ValidationTokens.submit(token:for:hosts:trace:)`, which checks the host again before it sends, or without one the user confirms they followed the text; then `threepid_creds` `{sid, client_secret}`), `m.login.dummy`, unknown stages through the fallback page; `GET /register/available`. | Each stage is a `UIAStage` case; unknown stages use fallback, never a dead end. The password is a `StrongPassword` (the one `PasswordStrength` rule, CR-W11-22), so a weak one is never sent; `M_WEAK_PASSWORD` ends as `SignInFailure.weakPassword`. The code's answers are the reset's typed `TokenSubmission`: a wrong code (`success: false`, `M_TOKEN_INCORRECT`, `M_INVALID_PARAM`) or too many attempts (429, `M_LIMIT_EXCEEDED`) asks for the code again with the refusal shown, and an ended validation session (`M_SESSION_EXPIRED`, `M_NO_VALID_SESSION`) asks for the number again. A number the server refuses (`M_THREEPID_IN_USE`, `M_THREEPID_DENIED`) asks for a number again with the refusal shown (DESIGN 3.22.12). A phone token refused with `M_THREEPID_MEDIUM_NOT_SUPPORTED`; a `submit_url` that is malformed or names a host outside the homeserver, its declared identity server and its issuer (`http` only to the local insecure homeserver itself; `ValidationHosts`, the one trust rule of every code Fabric posts, built from the discovered `HomeserverProfile`); and every operation without a phone token request of its own (login-token generation, the guest upgrade, parked account operations), which post no code at all, complete `m.login.msisdn` in its fallback page (`UIAContext.phone`, CR-W4-13). |
| QR and login tokens | `POST /login/get_token` (UIA) to sign in another device; `m.login.token` accepted on this device. | Generating is offered only to an account whose stored `CredentialAPI` is `.legacy` (1.10; the endpoint's UIA does not work with the OAuth 2.0 API) and only while the capability `m.get_login_token` with `enabled: true` is in its stored server facts (`LoginTokenModel` over `AccountLoginTokens`, ES 1.8.11; absent or `false` means unable, as the spec's SHOULD says; never a guest, S12); `M_LIMIT_EXCEEDED` holds a wait of `retry_after_ms` (60 s without one); the server's UIA always asks again, through the account's authentication sheet; the token is never logged or stored. Signing in with one is offered only where `GET /login` lists `m.login.token` with `get_login_token: true` and no flow carries `oauth_aware_preferred: true` (S14) (`SignInModel.signIn(code:)`, ES 1.4.3); a refused token is `SignInNotice.signInCodeRejected` (CR-W11-23). |
| Guest | `POST /register?kind=guest` with only `initial_device_display_name` and no UIA (`SignInFlows.signInAsGuest`, CR-W12-16); offered only where the legacy registration API may be used (S14) and the server advertises v1.2 or later, the version whose list the guest profile follows and whose `whoami` reports `is_guest` (S12). The result is stored as a guest account (1.36). | `M_GUEST_ACCESS_FORBIDDEN` and `M_FORBIDDEN` end as `SignInFailure.methodNotOffered`. |
| Guest upgrade | `POST /register` with `guest_access_token`, `username` = the guest's localpart, the password and `device_id` = the guest's device, through the UIA engine below, as the upgrade journal of 1.36. | `M_USER_IN_USE`, `M_GUEST_ACCESS_FORBIDDEN` or `M_FORBIDDEN` before any UIA stage end as `GuestUpgradeOutcome.notOffered` with nothing changed (tuwunel, T7). |

The UIA engine is one resumable state machine used by login, registration,
cross-signing reset, device deletion, password change and deactivation.

```swift
/// The state of one user-interactive authentication exchange.
package enum UIAState: Sendable, Equatable {
    /// The server listed flows; the client picks the first flow whose stages it supports.
    case challenged(UIAChallenge)
    /// A stage needs user input (password, token, terms, email link, fallback page, OAuth approval).
    case awaitingStage(UIAStageRequest)
    /// Credentials were submitted; waiting for the server's answer.
    case submitting(UIAStageKind)
    /// The server accepted; the protected request completes with this result.
    case completed
    /// The user cancelled, the session expired, no flow can be completed or the server's stage parameters are
    /// invalid; the protected operation returns to its consistent state.
    case abandoned(UIAAbandonment)
}
```

Invalid `m.login.terms` parameters (ES 1.2.3, CR-W2-13) end the exchange as
`abandoned(.invalidParameters(.terms(problem)))` without asking or submitting
anything: registration fails with
`SignInFailure.interactiveAuthentication(.invalidParameters(_))`, which the
sheet names, and a parked operation ends without asking,
`OperationIntentEnd.authenticationUnavailable(.invalidParameters(_))`
(CR-W12-87). An empty `policies` object is valid: the stage is submitted once
without a page (`UIANextStep.submitTerms`, CR-W2-16).

`m.oauth` is valid only on `/keys/device_signing/upload` (client-server
`_index.md`), so its one action is `org.matrix.cross_signing_reset`: the stage
opens the account-management URL with that action through `WebAuthenticator`,
then retries with the same UIA session. Device deletion and deactivation on a
server that supports the OAuth 2.0 API are never UIA: the client MUST NOT send
`deleteDevice`, `deleteDevices` or `deactivateAccount` there and refers the user
to the account page instead (`AccountManagementPolicy`, 1.34; CR-W11-28). A parked operation's sheet (ES 1.4.5) opens the
`m.oauth` URL, an SSO, reCAPTCHA or unknown stage's fallback page, or the
phone stage's, in the default browser on Continue in Browser and retries with
`auth: {session}` on Done; it plans with
`SupportedAuthStages.parkedOperation` (no email stage, which needs a token
request only registration has), and a challenge it can never finish ends the
operation typed (`UIAImpasse`) instead of asking again (CR-W12-87). The
automatic stages (`m.login.dummy`, `m.login.terms` with an empty `policies`
object) never reach the sheet: an account operation answers them in
`InteractiveAuthProgress.receiving`, and an identity operation (1.28 step 2)
in `IdentityAuthentication.receiving` (`UIAPlanner.automaticAnswer`), each
once, so a repeat the server did not complete ends `noProgress`. A wrong
password re-prompts in `awaitingStage`; it never abandons a journaled
operation (C67).

Creation after a token arrives, in the order production writes it
(`AccountCreation`, `AppStoreCreation`; checked against the code):

1. Registry row `creating(creatingKey)` (`AccountRegistry.create`,
   AccountRegistry.swift:87-113, called at AccountCreation.swift:39).
2. `KeyCustodian.createSealingKey` (new random `store_id`), then
   `creating(creatingStore)` (AccountCreation.swift:48-52).
3. DC creates `store.sqlite.creating`, brings every module to its current
   version, sets `awaitingFirstSync`, checkpoints and renames the file into
   place (`AccountStoreFile.create`, AccountStoreFile.swift:37-64, called at
   AppStoreCreation.swift:51; backbone 2.6, 3.8). The store now exists and
   holds only its schema and metadata.
4. One fenced transaction writes `identity_binding` (host UUID, key check,
   watermark 0, the current boot session, this build, `gate = pending`)
   (AppStoreCreation.swift:66-68).
5. EI's custody check matches the item to that binding and publishes the key
   that the next transaction's sealed columns need. Any verdict but `usable`
   (a Keychain that needs interaction, for example) stops the creation here,
   without a kill (AppStoreCreation.swift:69, 111-118).
6. EI's creation transaction writes `olm_account` (new identity keys and
   signed `device_keys`) with its first `e2ee.uploadKeys` intent, the sealed
   `credentials`, and the bootstrap checklist with every item pending; each
   item's work starts at its first evaluation (1.12) (AppStoreCreation.swift:72-76).
7. Registry `active` (AccountCreation.swift:59).

The creation transaction (step 6) is the creation's one commit point: nothing
before it holds a token, and nothing after it but the registry's `active`.
Until it commits, the store holds its schema, its metadata and at most the
binding: nothing sealed, no token, no user data, and no owner ever ran on it
or sent anything for it. Recovery reads that commit point and nothing else:
whether the store's `credentials` row exists, through a read-only connection
without the key, as the custody check reads the binding
(`StoreBindingReader`). The row exists exactly when step 6 committed, since
its writes are one transaction. Neither the file's existence nor the binding
says it, because step 3 puts the file in place before steps 4 and 6, and the
registry cannot say it either: `creating(creatingStore)` is written before the
store exists, and a registry write after step 6 would leave a window in
which the store holds the tokens and the registry does not know it. The read
has three outcomes:

| The read | Recovery |
|----------|----------|
| committed: the `credentials` row exists | finished: the row becomes `active` (for a row that `replaces` a guest, the compare-and-set of 1.8 over both rows), because its store holds the device's tokens |
| not committed: a `creating(creatingKey)` row (its store step never began), no store file (the file or its account directory answers `ENOENT`), or a store without the binding, or a bound store without the `credentials` row | undone: its store files (`store.sqlite.creating` leftovers included), then its item, then its row (`AccountRegistry.remove(_:expected:)`, whose production contract already lets the app remove a `creating` row), each tolerating "already gone", so a kill or a failed step (a Keychain that cannot delete the item now) repeats the undo from where it stopped. That deletes nothing backbone 5.4 protects, and is the general form of 1.7's rule for an item without a store |
| unknown: looking for, opening or querying the store failed (any error but `ENOENT` when looking for it, such as `EACCES` on the account directory; an I/O error, a busy or locked file, a damaged file) | nothing changes, and the next read decides. A store that cannot be read is never undone, since it may hold the device's tokens, and never finished, since it may not |

`CreationRecovery` (FabricAccount `Login/`, with `AccountCreation.undo` and
`SealingKeyCreator.abandon(_:)`, which deletes an item it created without a
consent value) applies this to every row left `creating`, in the app only:
at every app launch, when the runtime starts and before its coordinator
acquires any account (no creation of an earlier process can still be running,
because only the app creates accounts and only the holder of `app.lock`'s
`LOCK_EX` runs as the app, backbone 3.3; a duplicate launch hands over and
exits, PN 1.8.7); at once in the same session after a creation that failed without a
kill; and from `GuestRemoval` (1.36). No run touches a creation that is
still running in this process (another window's sign-in, a `replacingGuest`
completion, or a sign-in started before the runtime), since nothing guards
that creation's files; after a failed creation it resolves that creation's
row only. Absence is read one way throughout: only `ENOENT` means absent (the
"not committed" row, the undo's "already gone" checks and
`SealingKeyCreator.abandon`), and any other error is unknown. It sends no
request. A row at `creating(creatingKey)` is read like any other: its store
step never began in production, so its store answers `ENOENT` and it is undone,
but a store that is there is never deleted unread (CR-W12-30). The live
creations are one `LiveCreations` set per process (`RuntimeEnvironment.creations`),
which `AccountCreation` fills from before its row until `create` returns; a
creation that fails after its creation transaction committed is finished at
once and `create` returns the account. This is what
production's own comments promise ("the next launch completes or undoes",
AccountCreation.swift:118-119, AppStoreCreation.swift:24-26) and what nothing
in production performs today: `AccountRegistry.remove(_:expected:)` has no
caller for a `creating` row, and the coordinator never owns one. W12.5 builds
it for every account, and W12.4 adds the guest's parts (the compare-and-set of
1.8 for a row that `replaces` a guest, and the run from `GuestRemoval`). The
keyless server device of an undone creation is listed under "Other sessions"
for removal.

`AccountCreation.create(for:)` takes an `AccountGrant` (`member(SignedInSession)`,
`guest(GuestSession, GuestName)` or `replacingGuest(SignedInSession,
AccountKey)`); a guest's creation writes the row with access `guest`, the
binding with the gate confirmed from local evidence (1.36), the credentials
with access `guest`, and, in the creation transaction, the name typed on the
guest page as an `edge.profileEdit` intent; it is otherwise the same
sequence. A member store created because an upgrade landed on another device
(`replacingGuest`, `upgradedOnNewDevice`, 1.36) has `replaces` set on its
row, becomes `active` in the compare-and-set that retires the guest (1.8),
and so finds the retired guest store at its first acquisition as it finds
every retired store of its user (`RetiredStores`, whose salvage sources
include `replacedAtUpgrade`): it salvages the inbound sessions and the
verified identity pins (1.11) and carries over what the guest held on the Mac
(DC 9.10).

A member sign-in of a guest's user. When a member grant's user ID and
homeserver equal those of a guest row that is `active` or `softLoggedOut`,
the server has made that guest's user a full account: a guest has no
password, so only an upgrade (perhaps one whose answer was lost, 1.36) lets
the user sign in as it. The user may do so through Add Account with the
password chosen in the upgrade sheet instead of "Finish creating your
account". `AccountCompleting` then creates the row as
`replacingGuest(session, guest)`, exactly as for an upgrade onto another
device: the row becomes `active` only in the compare-and-set that retires the
guest `replacedAtUpgrade` (1.8), its store salvages the guest store and carries
over what it held, and the guest's device is offered for removal (1.12). The
completion runs in `GuestUpgrade`'s queue for that guest, after any attempt or
recovery of it in the app has ended, so the two never decide about one guest
at once. So a sign-in cannot make two ownable rows of one user out of a guest
either. Two member rows of one user remain possible (1.36, residual risks).

### 1.10 Credentials and token refresh

`CredentialStore` implements `CredentialSource` (declared in FabricAPI) for
every process; `TokenRefresher` exists only with a `FencedWriter` (backbone
3.4), so only the owner refreshes and two processes can never spend one
refresh token (C57).

```swift
/// What a requester can use now.
package enum CredentialRead: Sendable {
    /// A token with the generation it belongs to and the access it was issued with (`TokenAccess`, declared
    /// in FabricAPI beside this enum and stored as `credentials.access`, 1.36; FabricAPI cannot name
    /// FabricAccount's `AccountAccess`); requests carry the generation, and a guest token's requests follow
    /// ES 1.3.7's guest rule.
    case token(AccessToken, CredentialGeneration, TokenAccess)
    /// The sealing key is not available, so the sealed token cannot be read.
    case unavailable(Unavailability)
    /// The account is soft logged out, retired or logging out.
    case notSignedIn(AccountStage)
}

/// The owner-only refresher; one refresh in flight per account.
package actor TokenRefresher {
    /// Created only from the account's fenced writer.
    package init(writer: FencedWriter, sender: any RequestSender, time: TimeSource)
    /// Re-reads, refreshes once, commits the new pair, then returns it.
    package func refresh(after rejected: CredentialGeneration) async -> RefreshOutcome
}

/// The result of a refresh attempt.
package enum RefreshOutcome: Sendable {
    /// A newer generation exists or was just committed.
    case refreshed(CredentialGeneration)
    /// No refresh token, or the server answered definitively; the account moves to the given stage.
    case ended(SessionEnd)
    /// The attempt failed transiently; the coordinator waits under the central retry policy.
    case retryLater(FailureClass)
}
```

Refresh sequence (single flight per account inside the owner):

1. Fenced read of `credentials`: if `generation` is newer than the rejected
   one, return `.refreshed` without a request (another refresh, or the token
   another process saw is already replaced).
2. Commit `refresh_state = inFlight` (power-safe, before the request leaves,
   backbone B3), then `POST /refresh` (legacy servers that issued a refresh
   token) or the token endpoint with `grant_type=refresh_token` (OAuth,
   endpoint from the persisted `oauth_session`, so no metadata fetch is needed
   offline, C58). The coordinator holds a refresh request until the network
   path has been satisfied for 5 s (`stablePath`), so a refresh is never the
   first packet into a re-associating Wi-Fi.
3. On 2xx: one fenced transaction stores both tokens with `generation + 1`,
   `refresh_state = idle` and the token's schedule before anything uses them
   (commit-before-act, power-safe). The schedule is on the account's clock
   (`ServerClockEstimate`, the clock `phase()` judges it on): the issue
   instant is that clock's reading once the token response's `Date` was taken
   into it, which is the `Date` itself unless the server's clock was set back
   (the account's clock never goes back, so a pair scheduled on an older `Date`
   would read as due, or expired, the moment it was stored and be refreshed
   again at once, a storm); `expires_at` is issue plus `expires_in_ms`
   and `refresh_due_at` is issue plus half of it; both stay NULL when the
   response carries no `expires_in_ms`. The margin is therefore half the
   lifetime: a 5-minute Synapse token is refreshed 2.5 minutes before it
   expires, tuwunel's 7-day one 3.5 days before. Requests then resume with the
   new generation.
4. A token answer (`POST /refresh`, an OAuth token endpoint) waits 120 s for
   its first byte (`TimeoutProfile.tokenRotation`), not 30 s: once the server
   has answered, the refresh token is spent, and tuwunel takes it back only
   within its 15 s reuse grace and removes the device on a reuse after it, so a
   slow answer is waited for instead of being given up and the spent token
   resent. On `outcomeUnknown` (a connection lost after sending): retry the
   same refresh token at once while the path stays satisfied. The spec keeps the
   old token valid until the new one is used (S3), so a replay is always safe
   there and on Synapse; tuwunel narrows that to 15 s by default
   (`refresh_token_reuse_grace`, T3) and, past it, takes a replayed token for a
   stolen one and removes the device (`refresh_token_reuse_revoke`, on by
   default). `refresh_state = inFlight` is committed before the request
   leaves, and whoever owns the account next (this process after a restart, or
   the other process after a hand-over) replays the same refresh token as its
   very first request, before sync, any intent or any job
   (`TokenRefresher.prepareForRequests`, called by the lease's run before it
   starts a loop, in either role: `AccountRuntime.prepareRequests`; proved
   through the production process runtime by
   `TeardownRefreshSettleTests.quitDuringTheOwnersReplayStartsNoLoopAndLeavesTheMarkerForTheNextOwner`,
   where the replay is the only request the server sees). A teardown requested
   meanwhile settles it as below (CR-W13-103). A yield waits up to 5 s for an
   in-flight refresh to commit before closing the writer (backbone 3.3): a
   refresh this owner is running (`finishInFlight(within:)`), never a stored
   `inFlight` marker with no refresh running (a transient failure, a session
   the server ended, a predecessor's kill), which is left for the next owner.
   How soon the replay comes is how soon the next owner starts: at a quit, the
   agent takes the lease once the yield ends (at most 5 s); after a crash of
   the app, the agent, blocked on the account's lock, takes it as soon as the
   kernel releases the dead process's lock; with no other process running, at
   the next launch. The replay also waits for a satisfied path (step 2).
   So a lost answer, or a kill between the server's answer and Fabric's
   commit, followed by a replay more than 15 s after the server rotated, can
   cost the device on a server with tuwunel's defaults: when nothing else of
   Fabric runs and the app is launched later, or when the path stays down past
   the grace. That is reported as `deviceRevoked` with the store kept and
   salvaged on the next sign-in (1.11), never as data loss. Within one
   process, a slow answer is waited for (`TimeoutProfile.tokenRotation`, 120 s)
   rather than given up, so the spent token is not resent while the server is
   merely slow.
5. Definitive answers: `M_UNKNOWN_TOKEN` with `soft_logout: true` →
   `softLoggedOut(.serverRequested)`; `M_UNKNOWN_TOKEN` with `soft_logout`
   false or absent, or OAuth `invalid_grant` → confirm once with
   `GET /account/whoami` on the current token: 200 means the server
   contradicted itself (treated as `serverTransient`, `fault` log), 401 means
   `retired(.deviceRevoked)`. While the account store holds a
   `guest_upgrade` row (read in step 1's fenced read), `M_UNKNOWN_TOKEN` with
   `soft_logout: true`, and the `whoami` 401 that confirms one without it,
   move the account to `softLoggedOut(.upgradeInterrupted)` instead, in
   whichever role owns it:
   the server may have replaced the guest's token with the upgraded
   account's, which only the app's upgrade journal can tell (1.36), and a
   retired row would never be owned again (PN 1.3.2).
   `M_USER_LOCKED` and `M_USER_SUSPENDED` (a lock's 401 carries
   `soft_logout: true`) are never a token answer: the session, the store and
   the keys stay as they are, and only the refused intent parks
   `accountRestricted` (backbone 5.1, CR-W0-17). A lock lifts with the first
   authenticated request begun after it that is answered, and the owner
   reopens every restricted park at once. A suspension lifts when a request
   of a kind it refused (the operation and path parameters bar the
   transaction ID) begun after that refusal is answered (CR-W0-18): the
   owner's rate-limited probe (the oldest restricted park reopened at the
   owner's start and once per maintenance cap), the user's retry of a parked
   item, or the same action done again with nothing parked; the rest are
   reopened then. Nothing else, `/sync` included, proves it lifted. An
   attachment's upload counts as a request like any other: its refusal marks
   the account restricted and its later answer proves the lift (CR-W0-19).
   Whichever role owns the account stores a lock, with the server's reason,
   in the registry's `account_lock` (either writer, `StoredLocks`) and removes
   it when the lock is proven lifted or the account is found suspended
   instead; a suspension is never stored. A process that starts owning the
   account starts its restriction watch from the stored lock, so its first
   answered request clears it, and the app shows the account locked from its
   first frame (CR-W12-72). Transport errors, 5xx, HTML bodies and
   metadata failures are never definitive (C58); they return
   `CredentialRecovery.retryLater(failure)` to the coordinator.

A non-owner that receives `M_UNKNOWN_TOKEN` gets `waitForOwner` from
`tokenRejected` and submits the `refreshCredentials` command so the owner
refreshes now instead of at its next long-poll failure.

Fabric never ends a session on its own reading of a rejection: only the
server's answer to a refresh or to `whoami` does (steps 4 and 5). When the
token a refused request led to is refused too before any request with it was
accepted (a server that refuses every fresh token, a worker that does not know
the token yet, or a rejection Fabric took for that token by mistake), the next
refresh waits a pace that grows with each such refusal in a row: 2 s, doubling
to 300 s (`TokenRefresher.refusalPace`), and every request that waits for it is
held, not failed. An accepted resend (`CredentialSource.resentTokenAccepted`)
ends the row; a proactive refresh does not. (Until 2026-11-15 the second
refusal ended the session softly, and an integration test showed one refresh
followed by that soft logout on a loaded Mac.)

A refresh that failed transiently (5xx, 429, an HTML page, an answer lost
after the resends of step 4) is not sent again, by any trigger, before the
pause it set ends: the `mustSucceed` backoff without jitter, 2 s doubling to
300 s, or the server's `Retry-After` (`RefreshPace`). The stored token is used
meanwhile, and the proactive timer waits exactly that pause
(`RefreshTarget.pauseRemaining`). A network that is down sets no pause: the
refresh waits at the stable-path hold.

A request reads its token through `CredentialSource.usable(for:)`: the owner
first refreshes a token the account's clock shows past `expires_at`
(`TokenRefresher.refreshIfExpired`), so after a wake, a refresh that came late
or a clock that moved, the refresh is the first request, every request that
reads meanwhile waits for that one refresh, and none is spent on a certain
401. The owner's lease start does the same through `prepareForRequests()`.

Proactive refresh (attacks R1-B11, R1-P12, R2-PERFORMANCE-06). The schedule is
persisted, so every owner can act on it, whichever process received the token:
a lease-scoped `ProactiveRefreshTimer` in the owner compares the server-time
estimate (the newest `Date` seen in this process plus `ContinuousClock` time
since, backbone 3.7) with `credentials.refresh_due_at` and refreshes once the
estimate passes it, at a quiet moment: never before the first sync segment of
the lease or of a wake has committed, never within 5 s of a path change, and
never after `willSleep` until the next wake. The timer sleeps on
`ContinuousClock` until the due instant and re-evaluates at wake and at every
acquisition; nothing local is persisted (Law 14). With tuwunel's default
7-day lifetime that is a refresh every 3.5 days in whichever process owns at
the time, including an agent that took over after the app quit, instead of at
wake when the token expired overnight. When the estimate shows the token
already past `expires_at` (the Mac slept through the whole lifetime), the
owner refreshes as its first request after the stable-path hold instead of
spending a request on a certain 401, whichever request asks for the token
first (`usable(for:)` above). The Mac's clock, where it stands in for a server
that sends no readable `Date`, is read once, at the first undated answer, and
advanced by `ContinuousClock` from there, so setting the Mac's clock forward or
back afterwards moves no schedule. A token with no schedule (no lifetime) is
refreshed only reactively, at the first 401, with the stable-path hold of
step 2.

### 1.11 Soft logout, device revocation and the logout journal

| Situation | Stage | What is kept | Recovery |
|-----------|-------|--------------|----------|
| `soft_logout: true`, or the refresh token expired softly (T3) | `softLoggedOut` | everything; intents park `signedOut` (backbone 4.3) | Re-authenticate constrained to the same user and device: legacy `POST /login` with the existing `device_id` and `refresh_token: true` (the refresher adopts the issued refresh token with the pair, 1.9), OAuth with the same `urn:matrix:client:device:` scope. Then the continuity check: own `/keys/query` must list this device with identical Ed25519 and Curve25519 keys. Pass: back to `active`, parked intents resume. Fail (the server dropped or replaced the device): the new session is ended and the store retires with `deviceRevoked(.keysMissingAfterReauth)`. The new session is this Mac's own device, so only an answer that proves it belongs to another account or another device ends it (the lead's decision of 2026-11-16, audits once-and-order-4 A-4 and -5 G-1: ending it deletes the device and its keys at the server, turning a soft logout that needed only a password into a new device and a new verification). A check that fails for a reason that can pass (no connection, a timeout, a 5xx, the server's limit) is tried again on the app's growing pause (`RetryPolicy`, `userVisible`) until it is answered or the person cancels, the sheet saying it is checking; the same holds for OAuth's `whoami` with the new token. A check the server refuses, a cancelled check and a pair the store could not take end nothing: the new tokens are dropped unused and the account stays soft logged out with its device and keys. A guest's upgrade (1.36) runs the same check a few times within a minute (nobody may be watching, at launch) and, unchecked, ends nothing either. Every session the re-authentication discards (a sign-in as another user or on another device, and a device the check proved dropped or replaced) is ended with the API that issued it, through the same `ServerLogoutRequest` as the journal's `serverLogout`: `POST /logout` after a password or SSO sign-in, RFC 7009 revocation of the access token and then the refresh token, with the client ID, at the revocation endpoint after an OAuth one, and never the legacy `/logout` for an OAuth token (the spec: a client uses only the API that obtained its current token). Best effort: a failure is logged, and the device it leaves is offered for removal in the sessions list. |
| `soft_logout: false`, `invalid_grant`, refresh-token reuse revocation, own device missing from own `/keys/query` while the token is rejected | `retired(.deviceRevoked)` | the store, read-only, byte-identical | "Sign in again" creates a new device and a new store (never the old device ID, S2, C9). The new store imports every inbound Megolm session of the retired store through the import path (provenance `imported(.retiredStore)`, job `e2ee.salvageRetired`, below), so history stays readable and reaches the backup, and offers the old device for removal (`retiredSessionsOffered`, 1.12). The retired store is removed only with consent. |

Salvage of retired stores (`e2ee.salvageRetired`). Nothing in production ran
it before W12.5: `RetiredStores` (FabricAccount) exists without a caller,
no job of that name is registered, and `ImportSource.retiredStore` has no
producer. W12.5 builds it as follows, for every account.

- Previous owners. An account the registry retires while a process owns it (a
  revoked device) is yielded with `YieldReason.retired` (PN 1.3.2): a response
  that is receiving bytes is finished, so the room keys only the old device
  received reach the retired store, and the stage re-check keeps every process
  from owning it again. Whether a process may still commit to a source is read
  with a non-blocking exclusive `flock` of its `owner.lock`
  (`RoleLock.probeOwnerLock`, which creates nothing) before the last chunk's
  rows: while it is held the last chunk commits what it read and leaves the
  source `running`, and a chunk with nothing new fails as transient and waits
  out the maintenance backoff (CR-W12-30).
- Sources. A member owner reads its user's retired accounts from the registry
  before its first transaction (`RetiredStores.of(user:on:in:paths:)`), the
  same read that gives `retiredSessionsOffered` its devices (1.12). The
  sources are the retired stores whose file exists and whose retirement left
  the key readable: `copiedFromAnotherMac`, `rolledBack`, `deviceRevoked`,
  `storeIdentityConflict` and `replacedAtUpgrade` (`salvageSources`, which
  W12.4 extends by the last), never `sealingKeyLost` or `storeMissing`. The
  job is registered in member owners only (`DrainPolicy.appOnly`, priority
  3), so the agent stays light; a guest registers none (1.36). The drain runs
  it at the acquisition's wakeup, like every job.
- Once per source. The new store's e2ee module records each source in
  `retired_salvage` (1.5): the source's last merged `session_nid` in every
  chunk's transaction, and `done` in the transaction of its last chunk.
  `prepareChunk` plans the first source of the list that is not `done` or
  `unreadable`, from its cursor. So a finished source never runs again, and a
  kill, a yield or a failed chunk repeats from the cursor: a failed chunk
  waits out the maintenance backoff and is planned again in the same lease
  (`JobDrain`), and the next acquisition plans it again whatever happened. A
  merge of a copy the store already holds changes nothing (1.21), so a
  repeated chunk imports nothing twice. A source is recorded `done` only once
  its previous owner can no longer commit to it: a yielding owner may still
  finish a `/sync` response (PN 1.3.3) carrying room keys that only the old
  device received, so while a process may still own the source, its last
  chunk leaves it open (PLAN W12.5, build note d).
- Reading a source with its own key. The first `compute` of a source in a
  lease runs the source's custody check (`StoreCustody.check`, which never
  writes, 1.7) only to obtain its key: the check publishes the key to the source's `AccountSealingKey`
  whenever the item matches the store, a retired store included, and the job
  never records the verdict. It then opens readers on the source with that
  key (`StoreOpening.openReaders`, `query_only` connections that never
  checkpoint, so the retired store stays byte-identical) and reads the next
  chunk of `inbound_megolm` rows after the cursor (`SalvageChunkSize`: 500 in
  every composition root; `RuntimeEnvironment.salvageChunk` lets a crash test
  choose fewer, CR-W13-103), unsealed with the source's key
  and resolved to room and user IDs through the source's own interning. It
  reads only the columns the e2ee module has had since its first version, so
  a store retired under an earlier build, which nothing migrates, reads the
  same way. A key the Keychain cannot give now (`waitingForKey`, `undecided`)
  and a read that fails fail the chunk as transient. A source that can never
  be read (the custody check finds the item absent or mismatched, looking for
  the store answers `ENOENT`, the only answer that means absent, 1.9, or the
  opening answers `unreadable` or `corrupt`) is recorded `unreadable` with a
  `notice` log, and its history stays readable in the retired store.
- The import. `commit` merges each session by 1.21's single upsert with
  provenance `imported(.retiredStore)`, decrypts waiting events within 1.20's
  cap (the rest as `redecrypt_mark`) and leaves `backed_up_gen` NULL, so the
  backup takes the sessions, as `e2ee.importKeys` does (1.31). A session the
  merge rejects is counted, never fatal. The crash point `salvage.beforeCommit`
  is reached in `commit` before its writes (`fail` makes the chunk fail with
  an injected store failure).
- The pins. Only a source this Mac created and owned gives its pins: every
  source but one retired `copiedFromAnotherMac`, whose binding names another
  Mac, so its pins are that Mac's evidence and it gives its sessions only. A
  source retired `rolledBack` is an older copy of this Mac's own store, and
  its pins are copied like any other's (both decided under owner decision
  13's delegation). The source's last chunk copies each `verified` identity
  pin whose user the new store pins with the same master key or not at all;
  a pin of another key is evidence about an older key and is skipped, and the
  new store's own pins are never weakened. It marks `trust` for each
  copied user, so `CrossSigningReadinessLoop` re-checks
  `heldVerificationsSigned` after that commit (1.12) and signs a copied pin
  that carries no signature of the current user-signing key. A verified pin is
  this account's own evidence, made on this Mac; for a guest store it is the
  only record of the guest's verifications (1.24, 1.36).

FabricE2EE owns the job (`Salvage/`, new). It reads its sources through a
protocol that FabricRuntime implements over FabricAccount's `RetiredStores`
and `StoreCustody` and FabricStore's `StoreOpening`, since FabricE2EE does
not depend on FabricAccount (backbone G1).

Logout journal (C10, C66). The user confirms in a dialog that shows the keys
at risk: inbound sessions with `backed_up_gen IS NULL OR backed_up_gen <
current` and whether a trusted backup exists (backup report mode 12). The
wipe also discards the send queue, so the dialog first says how many
messages, edits, files, reactions and removals have not reached the server
("3 messages haven't been sent yet. Signing out discards them."), from the
outgoing repository's own count (`OutgoingRepository.unsentCount`), read when
the dialog shows and again at the press: a larger count at the press asks
again with it, and a count that cannot be read is said, never read as none.
Confirmation constructs `DestructiveConsent`; dismissal changes nothing.

| Step | Effect | Idempotence | Executor |
|------|--------|-------------|----------|
| `stoppingOwners` | Registry CAS. Every process whose coordinator owns the account yields it with `YieldReason.loggingOut` on the `accountsChanged` that carries the new stage: `/sync` work is cancelled at once (a logging-out account finishes no response), the reconciler's last pass is skipped, but the owner waits, within the last pass's 1 s bound, until the center lists its adds (`PresentationReconciler.awaitListingBeforeWipe()`: macOS lists an add some time after it completes, and the wipe that follows lists the delivered notifications, N-4), `CustodyMirror` finishes its in-flight write, the writer closes and `owner.lock` is released; the stage re-check under the lock keeps every process from owning it again (PN 1.3.2). Nothing about notifications happens here. | Re-entering re-posts the signal. | app |
| `savingServerLogout` | Reads credentials and writes Keychain item `<bundle id>.logout` (`auth_api`, homeserver, access token, refresh token of a legacy or OAuth session, revocation endpoint); `pending_server_logout` row. | Item add-or-replace for this account only. | app or agent |
| `wipingLocal` | Obtains the account's exclusive lease from its own process's `OwnershipCoordinator` (`acquireForWipe`, PN 1.3.2), never by opening `owner.lock` a second time (a second open in the same process conflicts with its own descriptor, backbone F1): if this process still owns the account (the `stoppingOwners` signal not yet handled), the coordinator yields it as above and hands the held lock to the wipe; otherwise it takes the lock, first asking any other holder to yield (`YieldReason.loggingOut`, backbone 3.3). Holding it proves that no owner, and so no reconciler, of the account exists in any process (attack R2-INTEGRITY-13). Under that lease, in this order: PN's `NotificationWipe.removeDelivered(account:)`, reached through EI's `NotificationWiping` protocol, removes every delivered notification with the account's identifier prefix (no ledger write: the store is deleted next, and no process can add a notification for the account after the removal, attack R3-NOTIFICATIONS-10), and lists again 1 s and 5 s later in the background of the wiping process to remove what macOS listed after the owner's wait (N-4; the next start's prefix sweep remains the last net); then it deletes `accounts/<AccountKey>/` (store, inbox, staging), `~/Library/Caches/Fabric/<AccountKey>/` (moved first to `~/Library/Caches/Fabric/.wipe-<AccountKey>` in one rename, so a media fetch still running in a window cannot make a folder in it again; only an acquisition makes that directory, BB 3.1, CR-W13-116), the sealing-key item. The `DestructiveConsent` these calls require is rebuilt by `RegistryJournalRunner` from the persisted `loggingOut` stage, which only the confirmation dialog can enter (the runner's file is on the consent allowlist). | The removal and each deletion tolerate "already gone", so a kill anywhere repeats them; a Keychain deletion the agent cannot perform (`unavailable`, `-25244`) leaves the sub-step for the app. When both processes run the step, the one that comes second finds the directory gone, either before it asks for the lease or from the lease itself (`WipeLeaseFailure.alreadyWiped`: the directory left while it waited for the first one's lock, and taking `owner.lock` never creates the directory, backbone 3.2), and goes on without a lease: no owner can exist once the directory is gone (CR-W13-71). | app or agent |
| `serverLogout` | `POST /logout` (legacy) or token revocation (OAuth: RFC 7009 at the persisted revocation endpoint, the access token and then the refresh token, with the client ID; `POST /logout` only when the metadata declared no revocation endpoint) using the pending item (`ServerLogoutRequest`). On 2xx, or `401 M_UNKNOWN_TOKEN` without `soft_logout` (the token is unknown: the device is gone), delete the item and the registry rows. `401 M_UNKNOWN_TOKEN` with `soft_logout: true` says the access token is merely invalid (it expired while the Mac was offline, or the server soft-logged-out the session) and the device is still listed (S2): a legacy session is renewed with the item's refresh token (`POST /refresh`, anonymous), the renewed pair replaces the item, and the logout is sent again at once. A refusal of the logout or of the renewal, any other 401, and an expired token of a legacy session with no refresh token leave the session listed: the attempt stays open and is made again, counted in the `pending_server_logout` row across relaunches, so the session ends when it is removed from another device (the next logout then meets an unknown token). Transient failures wait out the central retry policy. The pauses grow at the `mustSucceed` pace (to five minutes) on the sign-out's first day and at the `maintenance` pace (to an hour) after it. Thirty days after the sign-out (`begun_at`), or at once when the person presses Stop Trying, the attempt stops: the pending-logout item (the kept tokens) is deleted and the rows are removed with a `server_logout_notice` row in the same transaction. An OAuth session whose metadata named no revocation endpoint and whose token expired cannot be renewed or ended from this Mac: it stops at once with its own notice. The first failed attempt posts `accountsChanged`, and while an owed row has failed attempts Settings' pane list says under the account rows: "This Mac is signed out, but the server still lists its session. Fabric keeps trying. You can also remove it from Sessions on another device." with Stop Trying; a stopped attempt, and a `savingServerLogout` that could not read the credentials (the sealing key missing, the row unreadable or never written), say "Fabric could not end this Mac's session at the server. Remove it from Sessions on another device." and the OAuth case "This Mac's session can't be ended from this Mac. Remove it from Sessions on another device.", each with Dismiss, which deletes its notice row. Settings opens with no account signed in too, so the notice stays reachable after the last sign-out. | A repeated logout of a dead token returns `401 M_UNKNOWN_TOKEN`, which completes the step. A revocation endpoint answers 200 for a dead token (RFC 7009 2.2), so its 401 is `invalid_client` and counts as a refusal, not as an ended session. | app or agent, `RegistryJournalRunner` |

Ownership for sync never starts on an account that is logging out: the
coordinator re-reads the registry stage after it holds `owner.lock` and before
it constructs the writer, and releases the lock at once unless the stage is
`active` or `softLoggedOut` (PN 1.3.2). So a process whose standby thread was
already blocked on the lock when `stoppingOwners` committed cannot become an
owner of that account, and the only holder of a `loggingOut` account's lock is
the journal's wipe lease.

Gone is gone: once the journal removed the row, each process's ownership loop
of the account reads no row and ends (`RowRead.gone`), and a process that
forgot the account (`ProcessAccess.forget`) ends its change source and agent
access's relay over it, so nothing the account started runs on after its
sign-out, in the app or the background part (PN 1.3.2).

What the app keeps of an account outside its folders goes when it hears the
account leave, and at the next launch for an account whose sign-out finished
while the app was closed: its drafts and the last selection in `ui.sqlite`
(each names its room), its conversations' switches and Settings' tab and row in
user defaults (`AppComposition.forgetDeparted`). `agent.sqlite`'s
`agent_account` row (the key and a position digest, no room) is not removed
yet.

Before Sign Out… or Remove Guest Account… starts the journal, the app ends
every call of the account and waits for the hang-ups to be sent, at most 3 s
(`AccountCalls.departureHangUpBound`): from `stoppingOwners` on nothing sends
for the account again, so a hang-up queued after it would never reach the other
side. An invite ringing here is not declined: it stops ringing here and rings
on on the person's other devices.
Sign Out of All Devices… and Deactivate… end the account's calls where they
really proceed, with the same bound: Sign Out of All Devices… once the person
confirmed, since `POST /logout/all` asks for no authentication; Deactivate…
once the person answered the server's authentication step, before the request
that acts, so a deactivation cancelled at the password leaves the call going.

One order, in every process (attack R3-NOTIFICATIONS-10): owners stop at
`stoppingOwners`; notifications are removed and files deleted only under the
wipe lease. A notification presented by an owner's last segment before it
stopped is therefore removed by the wipe, and an owner cannot present after
the removal because none exists. A crash after `stoppingOwners` leaves the
account unowned (the stage re-check) until the journal resumes the same step;
PN's launch-time prefix sweep is only the backstop for a directory deleted
without its journal (PN 1.8.5).

Local completion never waits for the network. A kill at any step resumes the
same step at the next launch of either process. A step that has to wait for a
passing local failure (the registry or a store busy, a file not removed, the
lease not yet given, the Keychain) is tried again by the runner itself after the
`mustSucceed` pace's pause for that account's run of such waits, without a
relaunch or another change. When the credentials cannot
be read (`keyMissing`) or are already dead (`retired(.deviceRevoked)`),
`savingServerLogout` records that no server logout is possible and the
settings offer to delete the device from another signed-in session instead.
A guest's journal never sends `/logout`, because it is not on the module's
list (S12) and nothing could sign the guest in again; its confirmation says
that the guest account cannot be signed into again, except for a guest whose
upgrade was interrupted, where it says that the account can still be signed
into with the chosen password if the server already created it, and for a
guest another account replaced, whose data is that account's old session
(1.36). What the guest can
still do is leave its rooms (`POST /rooms/{roomId}/leave` is listed), so peers
stop sharing room keys with a device that never returns. The confirmation of
an `active` guest whose store holds no `guest_upgrade` row offers "Leave
conversations", on by default; when it is kept on, the compare-and-set that
enters `stoppingOwners` also writes one `pending_guest_leave` row per room the
store holds as joined or invited. While an upgrade is unresolved (a
`guest_upgrade` row exists and no `active` row replaces the guest, 1.36; a
`softLoggedOut(.upgradeInterrupted)` guest always holds one), the guest token may already act for the full account the
server made, and `POST /rooms/{roomId}/leave` acts on the user, not the
device, so leaving would take that account out of every room. Such a
confirmation therefore offers no "Leave conversations", writes no
`pending_guest_leave` row and uses the interrupted-upgrade sentence; what it
does first with a new device's row is 1.36's "Removal during an upgrade".
`savingServerLogout` then adds a row for any such room the stopped store
holds that the rows lack (a join committed by the owner's last segment),
writes the Keychain item with the guest's access token and the token's access,
and writes the `pending_server_logout` row. The guest's `serverLogout` step
sends one leave per row with that token (the coordinator applies the guest
rule, ES 1.3.7), deletes a row on 2xx, 403 or 404, ends the whole step on 401
(nothing can renew the token), and then deletes the item and the registry
rows. Without rows the guest's journal records at `savingServerLogout` that
there is no server step, as for dead credentials. An older build never runs a
guest's steps: the registry stores them under their own one-byte payload codes
(5 to 8 for `stoppingOwners` to `serverLogout`), which a build before this
release decodes as `AccountStage.unknown` and writes no transition from
(backbone 3.8; in production `StoredStage.logoutStep` answers `nil` for an
unknown byte, and `RegistryJournalRunner` advances only a decoded
`loggingOut(step)`), so an older agent that outlived the
update, already running with its registry open, shows the account as
`agentOutdated` and leaves every step to this build. This build decodes both
code sets to the same `LogoutStep`, and the row's `access` says which journal
runs. The post-wipe server logout
runs outside the intent engine because its store no longer exists (section 6,
issue 2). Its pending item also carries the identity tokens the account held
(`PendingLogoutRecord.identity`, read before the wipe): after the homeserver
logout it logs out of each identity server (`POST /account/logout` in an
`identityServer` scope of the logout journal), best effort, and never holds the
wipe or the journal back (1.37). A reinstall with Application Support deleted finds the orphan item
row of 1.7 and resumes nothing.

### 1.12 Device bootstrap checklist

`device_bootstrap` is re-evaluated on every acquisition and after every
login; each item is retried until `done` or explicitly `declined` (auth report
A7).

| Item | Done when | Intent |
|------|-----------|--------|
| `deviceKeysPublished` | `device_keys_state = published` and own `/keys/query` lists identical keys | `e2ee.uploadKeys` (with initial one-time and fallback keys) |
| `identityGateConfirmed` | `gate = confirmed` | `e2ee.confirmIdentity` |
| `crossSigningReady` | own identity is `verified`, or `noIdentity` was bootstrapped silently (1.28), or the user deferred verification | `e2ee.identityOperation(.bootstrapCrossSigning)` or the verification prompt |
| `backupDecided` | backup trusted and enabled (a known version whose trust allows uploads, `m.key_backup` not false), or declined by the user, honouring `m.key_backup` (S8): a preference that is `disabled`, set on this device or another, settles the item. The driver is FabricRuntime's `BackupDecidedDriver`, composed in member owners only (CR-W8-14); the acquisition evaluates it before the version read it asks for has answered, so `BackupDecisionLoop` (member owners, both roles) evaluates it again after each commit that changes the backup state or trust, while it is pending and can move | none until the user acts, unless `m.key_backup.enabled` is true and the key is obtainable: when the held backup key opens the known version and the stored trust does not reflect it yet (the key arrived after the read, through secret sharing), the driver evaluates the version's trust again with that key, after which the restore and upload jobs run by themselves |
| `retiredSessionsOffered` | no retired store of the user on this Mac has a device other than this one, or the user answered the offer of those old devices: removed them (`account.deleteDevices` with UIA; deleting a device the server no longer lists succeeds, as `device_management.yaml` lists only 200 and 401 and tuwunel removes an unknown device without error, T9; a server that answers 404 counts as removed) or declined it. The driver is `RetiredSessionsDriver` over `RetiredStores.devices(except:)`, read from the registry before the transaction (1.11) and composed in member owners by W12.5 (production composed only the gate, device-key and cross-signing drivers, OwnerParts.swift:152-155). With devices to offer it waits for the user (`awaitingUser`): Settings › Accounts lists them among the account's sessions as old sessions of this Mac (`DeviceSessions`), and the answer goes through `edge.deviceManagement`'s `answerOldSessions` action (`removed` after the deletion succeeded, or `declined`; the pane's `SessionsModel` sends `removed` once a sign-out that included an offered old session succeeded and left none the server still lists, since one it no longer lists counts as removed already, so the user may remove them one by one, and `declined` for Not Now), whose import records the item through `DeviceBootstrap.record`, its first production caller | `account.deleteDevices` when the user removes them |
| `heldVerificationsSigned` | every `verified` pin of another user (`verifiedThenChanged` pins excluded: a changed key is never signed) has a master key whose stored cross-signing data carries a valid signature by the account's current user-signing key, read back from `/keys/query`. Evaluated only once `crossSigningReady` is done or declined; while this device does not hold the current user-signing key the item waits (`awaitingUser`, with no prompt of its own: the key arrives with the verification of this device or the recovery key, which `crossSigningReady`'s prompt already asks for). A pin the server refused to sign counts as handled: when the pin's upload ends `signatureRejected` (the response's `failures` names it, or a definitive rejection) or `signatureNotVisible` (three read-backs without it), the recording transaction writes `held_signature_refusal` with the pin's master key and our user-signing key, and the condition skips a pin with a refusal for its current master key under the current user-signing key. So a refusal is attempted once per pair of keys: a new master key of the person, or a new user-signing key of ours (an identity reset), meets no refusal and gets one new attempt, and the kind's own retries cover transient failures (`mustSucceed`). Seeded in every store: production's `DeviceBootstrap.evaluate` inserts a missing item as pending, so a store from before this release gets it at its next acquisition. Unlike the other items it is re-checked after it is done (below) | `e2ee.uploadSignatures` per pin (1.24 step 1), with a held-pin payload (the pin's user and master key instead of a flow) |
| `agentRegistered`, `notificationPermission` | reported by PN | PN's intents |

`crossSigningReady` needs the own `/keys/query`, which a new account has not
run at its first acquisition, so whether an identity exists is unknown then and
nothing is started. The owner therefore reads the own cross-signing again
after each commit that changes trust inputs or account data and evaluates this
item (and, once it is done or declined, `heldVerificationsSigned`, below; no
other item's work restarts) when that records
something: while no master key is published the evaluation starts the silent
`bootstrapCrossSigning` once this device's keys are published (below), or finds
it running, and once this device reads back
as verified by the new identity it marks the item done. An identity that has
not verified this device waits for the verification prompt (`awaitingUser`,
recorded at the next acquisition); the user's deferral is recorded as
`declined`. Reading first keeps the owner from adding a commit to every trust
commit (FabricRuntime's `CrossSigningDriver` and `CrossSigningReadinessLoop`,
CR-W9-9). "No master key is published" means the own query listed none: a
listed master key that is invalid or does not parse is a published identity
(the trust graph reads it as no identity for trust only), so it waits for the
user like any identity that has not verified this device, and the silent
bootstrap never runs over it. Once a `bootstrapCrossSigning` of this store
ended `succeeded`, a reading of no master key is an own query older than its
publication: neither the loop nor an acquisition starts a second bootstrap
(the driver names the one that succeeded, and the loop keeps watching for the
query that reads the identity back). A recorded bootstrap that ended otherwise
or whose journal row is gone is not restarted by the loop; the next
acquisition's evaluation is its retry (CR-W9-15).

A Create Identity never replaces an identity that exists (only the reset
does). A press of Create Identity in Settings and the silent bootstrap's retry
can both run while the account has no identity; whichever publishes first
stores its keys here, and the other finds them: before its upload
(`ExistingIdentity`), and again when the server asks for a password before
taking the upload, which it does before replacing keys. At that challenge the
operation asks for the account's own device list again and waits for the
answer before asking anyone, so an identity another device published meanwhile
is seen too. It then ends over the identity it found, never asking: `succeeded`
when this device holds that identity's private keys (the other run here made
it), `concurrentReset` when it does not, which Settings answers as it answers
an identity another device published before the press (row K11's check before
Create Identity). This holds below that check too: for the silent retry, and
for a press whose check found nothing because the other run had not published
yet. A password given to a sheet that was already open is checked the same way
before anything is sent (`CreateIdentityNeverReplacesTests`; a real-window
check on build 11 saw the silent retry publish while a press waited, and the
press then ask for the password).

The silent bootstrap comes after `deviceKeysPublished`. A server holds no keys
of a device before the upload that carries them and refuses a signature over
them (a `failures` entry, or a 400), while a new account starts
`e2ee.uploadKeys` (independent lane) with nothing else ordering the two. So
`CrossSigningDriver` starts no bootstrap while `olm_account.device_keys_state`
is not `published` (it records no work, `awaitingUser`), and
`CrossSigningReadinessLoop`, which reads the publication with the own
cross-signing, only watches then; the commit that records the publication
marks `trust` (`OlmAccountStore.setDeviceKeysState`), so the loop evaluates
the item at that commit and the bootstrap starts. The bootstrap therefore
never takes `.serial(.accountSecurity)` or publishes an identity before the
server holds the keys its device signature covers. An upload that fails for
good (`UploadKeysKind.interpret` reads every rejection as broken local state)
leaves the account with no identity and the lane free; the next acquisition's
`deviceKeysPublished` evaluation asks for a new upload, and the loop starts the
bootstrap once it lands.

The device signature of every identity operation (the bootstrap's step 4,
`resetIdentity`'s step 4 and `adoptIdentity`'s step 2 of 1.28, which the user
may start before the upload landed, and a bootstrap an earlier build started
before it) is planned only once the keys are `published` too. Until then the
phase waits (`drain`) as long as a live `e2ee.uploadKeys` intent (pending,
awaiting observation or parked, retried as `mustSucceed`) may still publish
them, woken by the commit that records the upload or ends it, and is planned
again. When no live upload is left (it failed for good, or was cancelled) the
operation ends `deviceSignatureNotVisible` without sending the signature, so
the wait never outlives the upload and the lane moves on. A signature the
server refuses while a live upload may still publish this device's keys (one
an earlier build sent before they were, since it planned the signature without
waiting) is the same wait: the phase waits and signs again. A refusal of a
device whose keys the server confirmed, or whose keys no upload is left to
publish, ends the operation `deviceSignatureNotVisible`. Before, any refusal
ended the bootstrap, which the rule above does not restart before the next
acquisition, so a new account whose upload had not landed stayed without
cross-signing: other users saw its device unverified and its other devices
could not be cross-signed (CR-W13-106).

`heldVerificationsSigned` can become unmet again after it is done. A
verification completed on a device that does not hold the user-signing key
pins the peer's master key locally without a signature: a guest's always
(1.24), and a member device's before it holds the key (a new device not yet
verified, or one whose user deferred verification; production does this in
`VerificationMachine+Completion.swift`, `complete`). `e2ee.salvageRetired`
copies verified pins from the user's retired stores that this Mac created
(1.11), and an identity reset
brings a new user-signing key that signed nothing yet. Each leaves a verified
pin without the current key's signature. So the member owner's
`CrossSigningReadinessLoop`, which already reads after each commit that
changes trust inputs, also re-checks this item's condition once
`crossSigningReady` is done or declined, whether this item is pending or done
(a commit that stores a user-signing key is such a commit): a done item
whose condition no longer holds returns to `pending` (`DeviceBootstrap.record`)
and starts its work, and the loop evaluates it in the same pass in which it
marks `crossSigningReady` done. The order of salvage and the bootstrap does
not matter: whichever commits last, the item is checked after it. After an
identity reset the pins verified under the earlier key are signed with the
new one: a verified pin is this account's own evidence that a person's master
key is theirs, which a reset of our keys does not change, and 1.23 defines a
verified pin as signed whenever this device holds the user-signing key; a pin
whose key changed stays unsigned. This closes the gap for every account, not
only for guests (decided under owner decision 13's delegation), so W12.5
builds the item, its refusal record and the held-pin payload with the salvage
whose pins it signs, and W12.4 adds only the guest's side (a guest store holds
the item from its creation and its member owner evaluates it after the
upgrade). A refused or invisible upload, a flow's or a held pin's, ends its
intent succeeded once its flow learnt of it or the refusal is recorded (a failed
head would hold every later upload of `.serial(.signatureUploads)`, another
flow's and an identity reset's re-signing included). A held pin whose signing
became moot before its turn on the lane (the peer's master key or pin changed,
or our user-signing key did) ends succeeded without an upload, since the item
starts a new upload for the keys current then, and one whose stored object
cannot be signed records its refusal and ends succeeded too. A
confirmed one is merged into the stored master key object
(`CrossSigningKeys.adoptSigned`) in its recording transaction, so a trust
commit that comes before the user's keys are read back never starts a second
upload for it (CR-W12-30). Re-checking
a done item never repeats an upload the server refused: a refused pin stays
handled until one of its two keys changes (the table row), so the own and
peer key queries that commit trust inputs often cannot start a new
`e2ee.uploadSignatures` for it each time.

A guest's checklist is seeded with every item, but only
`deviceKeysPublished`, `identityGateConfirmed` and PN's items are evaluated:
a guest owner's first transaction composes `DeviceKeysDriver` and the same
`IdentityGateDriver` a member's does (OwnerParts.swift:152-155). Its
condition holds whenever the item is evaluated, because the gate's
`onAcquire` earlier in that transaction confirms a guest's gate from local
evidence (1.7), so the driver never starts `e2ee.confirmIdentity`; a guest
gate that were pending would make it start that intent, whose account-data
write the guest rule refuses with a `fault` (ES 1.3.7), which is the defect
the guest system test's identity-gate breakage shows. `crossSigningReady`,
`backupDecided` and `heldVerificationsSigned` stay pending with no driver,
loop or intent, and `retiredSessionsOffered` has no driver and is never
offered (deleting a device needs UIA a guest cannot answer, T5). After an
upgrade the member owner evaluates them as after a first sign-in, and
`heldVerificationsSigned` signs the pins of the people the guest verified
(1.24, 1.36).

### 1.13 Olm account, one-time and fallback keys

Key states (per `prekey` row):

```
generated(batch) ──upload intent commits bytes──▶ uploading(batch) ──2xx──▶ published
published ──pre-key message creates an inbound session (same transaction deletes the row)──▶ (gone)
published fallback ──replacement published──▶ superseded(at: ServerInstant) ──retention rule──▶ (gone)
```

| Decision | Rule |
|----------|------|
| Key IDs | From `olm_account.next_key_counter`, incremented in the transaction that generates the keys (which also advances the custody watermark, 1.7). At a boot-session change the counter jumps to the next multiple of 2^32 (1.7), so a store restored together with its Keychain item never regenerates an ID that a discarded timeline uploaded (the 11-character IDs hold 66 bits, V7). Never reused, so a retry can only resend identical bytes; tuwunel skips known IDs silently (T1). A server that refuses a batch (an error code such as "already exists", or a 4xx without one) gets a new batch under new IDs after a pause of one minute that doubles up to an hour, never given up (`fault` log per refusal): one refusal must not stop key upkeep for good, since a device whose keys run out, or whose device keys were never stored, cannot be written to. The refused batch's keys stay as published with their private halves (the server may have stored some before refusing), the device keys stay unpublished until a batch carrying them is stored, and a batch that carried a fallback key is followed by one carrying a new fallback key. Keys are never regenerated under the same IDs. |
| Upload bytes | The generating local step builds the whole `POST /keys/upload` body (device keys if unpublished, one-time keys, fallback key) and stores it in the intent payload. Remote retries send exactly those bytes (backbone 4.5). |
| Count authority | `otk_report` holds the last authoritative `signed_curve25519` count: from the `/keys/upload` response (`one_time_key_counts`, required) or from a sync response whose request was issued after the last upload response committed (`NormalizedBatch.issuedAtCommit`, section 7). Older sync counts are ignored, so an upload in flight never triggers a second batch. |
| Generation | When the authoritative count is below 25 and no batch is `generated` or `uploading`: generate `50 − count` keys (V7) in one batch. At most one batch exists at a time. |
| Count omitted | A sync response without `device_one_time_keys_count` is `Knowledge.unknown(.notReportedByServer)` (backbone 5.5): the spec allows omission when the count is zero (S1), so ignoring it would exhaust keys (element-android#3725) and reading it as zero would loop (matrix-js-sdk#5501). Fabric sends one confirmation: an empty `POST /keys/upload {}` whose response carries the authoritative count. `confirm_state` allows one confirmation per omission streak; it resets when a sync reports counts, when a pre-key message consumes a key, or when an upload completes. Any upload that carried no one-time keys (the confirmation, or a fallback rotation planned from a count that was already stale) and learns a count below 25 continues with a replenish batch in the same intent, so a confirmation asked for while a rotation was live, which the one-intent rule turns into a no-op, is not lost; a batch that carried keys never continues, so a server that keeps answering a low count cannot loop it (W13.1's `spec-minimum` sweep, BB CR-W13-3). |
| Ordering | Pre-key messages of a batch are applied in backbone step 2, key metadata in step 3, so new keys are never generated before the keys a sender just used are consumed (element-web#2782). |
| Private-half retention | A one-time key's private half is deleted only in the transaction that stores the inbound session it created (V9). Published one-time keys are retained up to 1,000 (servers may hold many; tuwunel holds 256, T2); beyond that the oldest are pruned by `e2ee.prune`. |
| Fallback rotation | When `device_unused_fallback_key_types` is known and lacks `signed_curve25519` while a published fallback exists, a new fallback joins the next batch; on publication the previous becomes `superseded`. Unknown (older servers) means no rotation. |
| Fallback retention | At most two fallback private keys (spec warning lines 251 to 261): the superseded one is deleted when a newer one is superseded, or when the server-time estimate passes `superseded_at + 1 h` and a later batch carried fewer than 100 to-device events (the spec's recommended per-response limit, so the backlog is drained). |

### 1.14 Device list tracking

```swift
/// What Fabric knows about one user's device list (backbone 5.5 mandatory cases).
package enum DeviceListState: Sendable, Equatable {
    /// Not yet queried since the user became tracked.
    case neverQueried
    /// Matches the server as of this commit.
    case fresh(asOf: CommitSeq)
    /// The server signalled a change, or continuity was lost, after the last applied query.
    case dirty
    /// The last queries failed; the stored list (if any) is stale.
    case failing(consecutiveFailures: Int)
}
```

| Input (all inside the batch transaction unless stated) | Effect |
|---------------------------------------------------------|--------|
| Every batch's step 3 (`CryptoIngest.applyKeyMetadata`), before the rows below: the own user | `tracked` if not yet (`neverQueried`, query intent); a no-op once tracked. The own list is followed whatever rooms the account shares, because the user's other devices must be known to answer their verification and secret requests (1.24, PN-S49) and to request, answer or accept forwarded room keys (1.22) even when no encrypted room tracks the user |
| A user joins or is invited to a room whose encryption is `encrypted` or `unknown` (DC calls `CryptoIngest.applyMembershipChanges` in step 5, section 5.2) | `tracked`, `neverQueried`, query intent |
| `device_lists.changed` names a tracked user (the own user always is) | `dirty_gen += 1`, state `dirty`; the query intent at once, unless the user is one a membership event of the same response is about (`KeyMetadata.membershipEventUsers`) and their list was answered within the last minute: a server may name a person in every sync that carries one of their membership events, a display name change included, so that read waits until the minute is up and the next batch past it reads every such list once (`DeviceTracker.markChanged`, `readHeldBack`). During the held minute the stored list is the last answer: the composer's row, a sent message's menu, the person's page and a conversation's details show the person's devices as that answer listed them, stale by at most the minute and never wrong, since a person named with no membership event of theirs (a device added, removed or signed) is read at once; and a send or a late share that needs the list reads it first, so nothing is encrypted to a list known to be stale (`DeviceListReadOnceIntegrationTests`) |
| `device_lists.left` names a user other than the own user | `untracked`; rows kept for attribution. The own user is never untracked |
| An applied `/keys/query` answer lists a device Fabric refuses (`DeviceKeysValidation`: an object naming another device or user than it is listed under, keys that are not one valid pair, a missing or bad self-signature, bytes with no canonical form, an object that does not decode) | the device is not stored, so no sharing choice gives it a key, every device included (an ID of a device already stored keeps that device and its known keys, as C64 keeps a known device listed with other keys, and is not counted); it is kept in `wrong_listing` with why (`ListingRefusal`, version 14), each answer replacing the user's rows and untracking removing them, so the composer's row, a sent message's menu (reason 7, `listedWrongly`, written at each send from the message's index, no notice sent) and the person's page count it among the devices that cannot read what is sent, "listed wrongly by the server", with nothing to press (`WronglyListedDeviceIntegrationTests`) |
| `NormalizedBatch.continuity == .initial(previous: nil)` (sync without `since`, where the server sends no `device_lists`) | every tracked user `dirty` (continuity-lost path; matrix-js-sdk#4591) |
| `NormalizedBatch.continuity == .initial(previous: token)` (a stream restarted from scratch while an older committed token is known) | intent `GET /keys/changes?from=<previous>&to=<next_batch>` marks the listed `changed` users `dirty` and untracks the listed `left` users other than the own user; if it fails definitively, every tracked user is marked `dirty`. No producer exists today (CR-W4-7): every DC restart is a continuity reset (DC 6.8, a filter change included, 6.2) that clears the token and marks every list dirty in the same transaction, so its skeleton carries `previous: nil`. The row is the consumer contract for a future producer, checked by `restartedStreamAsksKeysChangesAndDirtiesOnlyListedUsers`, `refusedKeysChangesDirtiesEveryTrackedUser` and `keysChangesListingOwnUserAsLeftKeepsItTracked` (unit, scripted server). A guest never asks (`getKeysChanges` is not on the module's list, S12): its tracker takes the definitive-failure path at once and marks every tracked user `dirty` |
| A share needs a user whose `validated_at` is older than 7 days of server time | re-query before sharing (C38) |

The own-user row is checked by `ownListIsFollowedWithoutAnyEncryptedRoom`
(unit: the first batch tracks the own user with one query intent, `changed`
keeps it pending, `left` does not untrack it, a re-applied batch adds no
query) and `ownNewDeviceIsQueriedWithoutAnyEncryptedRoom` (IT; tuwunel, nio:
a second device of the user logs in with no encrypted room shared, and its
Ed25519 key as nio published it is stored after the next batch) and
`ownCrossSignedDeviceRequestPromptsAfterTheDeviceListChangeOverTheRelay` (IT; the
in-memory to-device relay: with nothing tracked by the test, `device_lists.changed`
leads to exactly one query of the user and the second device's verification
request becomes a prompt, 1.24).

Oversized rooms (attack R3-PERFORMANCE-06). A room whose delta is applied in
state parts (backbone 2.1, DC 6.4 step 5a) gets one `applyMembershipChanges`
call per part, inside that part's transaction, with that part's member events
only; the final part passes only the membership changes it carries itself
(the own member event, the timeline's membership events). The work per
transaction is therefore bounded by the part, at most 500 tracked-user
upserts and the query intents for the users that became tracked (at most 2
batches of 250), whatever the room's size. DC yields the room's non-member
state events (they include `m.room.create` and `m.room.encryption`) in its
first part, before any member events (DC 6.4 step 5a), so the tracking
decision ("encrypted or unknown") uses the room's real encryption state and a
large unencrypted room tracks nobody. A re-applied part changes nothing: users
already tracked create no new intent.

`e2ee.queryKeys` (lane `.independent`, profile `mustSucceed`) batches up to
250 users with `timeout: 10000`. Its payload records each user's `dirty_gen`
at issue. The recording transaction applies a user's results and marks the
user `fresh` (recording the covered generation in `applied_gen`) only if
`dirty_gen` is unchanged. A user whose `applied_gen` is above the generation the
query was issued at already holds a list from a later query: for that user the
answer writes nothing (no device upsert, no deleted mark, no cross-signing keys
or pin observation), so an answer that completes after a newer one never
overwrites the newer list. A user merely marked dirty meanwhile, with no later
answer applied, gets the answer written (it is the newest list there is, and
its pending sender evidence is upgraded, 1.16 step 4) and stays `dirty` for the
next query, so a newly tracked user's devices are not held back one more round
trip. This is the spec's guard against overlapping `/keys/query` requests
(lines 310 to 333) as a column comparison, not a lock. Only the one
loop queries; other work that needs a current list (a share's wait, a history
bundle's notices, 1.30) marks the list dirty and waits for the loop's answer. Users listed in `failures` become `failing(n + 1)`; the
coordinator's per-server breaker and negative cache (backbone 4.6) bound
their retry rate, so dead servers cost a bounded number of requests per hour
(C75). A failing list is asked again: by the owner's timer
(`FailingListRetries`, one per lease) after a pause of 1 minute doubled for
each failure after the first, at most an hour, and at once for every list
already failing when a lease starts; and at once by a send that needs it,
which does not wait for that answer (a list asked again after a failure is
never waited for, C31): the send goes to the devices known and defers the
user, whose devices get the key from the recorded index once the list
arrives. Before, a list that failed once stayed failing until the user's
devices changed or they wrote to this Mac (the audit's A-2).

Validation of every device object: self-signature by the object's own
Ed25519 key over canonical JSON of the received bytes minus `signatures` and
`unsigned`; `user_id` and `device_id` equal the map keys; one Ed25519 and one
Curve25519 key. A listed device whose keys differ from the stored ones keeps
the stored keys, gets `conflict = serverChangedKeys` and is never a recipient
(the spec allows no key change for a device ID; this blocks server-side device
substitution, C64). A device missing from the response becomes `deleted`.
Cross-signing keys: master usage `master`; self-signing and user-signing
signed by the master key; invalid signatures make the identity `invalid`,
treated as no identity with a warning. The master key feeds `identity_pin`
(1.23): a first-seen key is pinned, another key turns the pin changed, and a
key whose private half the store holds (this Mac made, restored or was given
it, as after an identity upload whose confirming read lagged, 1.28 step 3) is
pinned `verified` instead.

### 1.15 Olm sessions, the to-device outbox and channel repair

- Selection for sending: the session to the peer with the highest
  `last_used_seq` (spec S10). At most 8 sessions per peer device are kept,
  pruned by `last_used_seq`.
- Every encrypted to-device payload is an `OlmPayload` with `sender`,
  `recipient`, `recipient_keys.ed25519`, `keys.ed25519`, Fabric's signed
  `sender_device_keys`, and `app.fabric.trace` plus `org.matrix.msgid` (same
  value) inside the content (backbone 7.4, Law 23).
- `e2ee.sendToDevice` (profile `mustSucceed`): a local step Olm-encrypts for
  up to 100 devices or 60 KiB, commits every successor session state with the
  complete request body and a fresh `TransactionId` (E2); the remote step is
  `PUT /sendToDevice/{eventType}/{txnId}` with exactly those bytes, retried
  with the same ID by either process after a handover. For a secret or a
  forwarded room key each attempt first drops the own devices no longer
  trusted (1.24, "Answering secret requests"). Plaintext to-device
  messages (withheld notices, key and secret requests, verification messages)
  use the same kind without the Olm step.
- `e2ee.claimKeys` (profile `mustSucceed`): `POST /keys/claim` with
  `timeout: 10000`, batched per send. Per device the result is a typed
  `ClaimResult`: `.key(SignedKeyObject)` (signature checked against the
  device's Ed25519 key, `fallback: true` accepted) creates an outbound session
  in a local step, and every channel it opens queues the late shares owed to
  that device (`OwedShareWake`); `.noKeysAvailable` records the device for a
  `m.no_olm` withheld notice, and while a room key, current or kept after its
  replacement, still owes the listed device a share, the same intent claims it
  again after 2 s, doubling to at most 600 s, until a key comes or the device
  no longer qualifies (the intent carries the device from round to round, so
  its claims never overlap; a send waits only for a claim that has not had its
  answer); a send also claims it again after an hour; `.transientFailure` (in
  `failures`, timeout, 5xx)
  keeps its shares pending under backoff, at once when the network returns
  (element-web#24138: never treated as "no keys").

Channel repair (C37). Any undecryptable Olm message from a peer device
(normal message with no matching session, MAC failure, or a lost message key
after de-duplication, V3) triggers, at most once per peer per hour (S10,
`olm_repair.last_repair_at` in server time): claim a key, create a new
session, send `m.dummy` over it, and reset that device's `key_share` rows of
every active outbound Megolm session to `pending` with their original
`from_index`; once the dummy is delivered, queue an `e2ee.completeShares` of
each of those sessions (one live per session), so the keys the peer missed go
out over the new channel at once, not with this account's next send in each
room. The trigger is the undecryptable message, not an existing broken
session, so it also works when no session ever existed
(matrix-rust-sdk#3427). Re-delivered messages are filtered by `olm_seen`
before decryption, so a duplicate delivery is never mistaken for a wedge.

### 1.16 `CryptoIngest`: inside the sync batch

`CryptoIngest` runs in backbone 2.2 steps 2, 3 and 5 of the batch transaction.
It never awaits the network (C40): anything that needs a request becomes an
intent in the same transaction.

```swift
/// Crypto effects of one sync batch, applied inside its fenced transaction.
package struct CryptoIngest: Sendable {
    /// Ingest for `device`, creating intents through `creator` (whose registry also holds `RequestKeyKind`) and
    /// reading DC, PN and the key backup through `sources` (5.2 D1, D13, P7).
    package init(device: OwnDevice, creator: IntentCreator, sources: DecryptionSources,
                 consumers: [any ToDeviceConsumer] = [])
    /// Decryption of room events, the inbound session merge and late keys (1.20, 1.21); DC's prepare stage,
    /// redaction step and eviction chunk call it directly (`preDecrypt`, `eventRedacted`, `eventsEvicted`).
    package let decryption: DecryptionService
    /// Step 2: to-device events strictly in server order; crash point `afterToDevice(k)` before each.
    package func applyToDevice(_ events: [Decoded<ToDeviceEvent>], context: IngestContext,
                               in txn: inout WriteTransaction) throws(StoreFailure) -> ToDeviceSummary
    /// Step 3: device lists, one-time key counts, fallback report, continuity.
    package func applyKeyMetadata(_ metadata: KeyMetadata, context: IngestContext,
                                  in txn: inout WriteTransaction) throws(StoreFailure)
    /// Step 5, per room savepoint: membership changes that affect tracking and rotation (S5). For a room
    /// applied in state parts, called once per part with that part's member events (1.14).
    package func applyMembershipChanges(_ changes: MembershipChanges, room: RoomId,
                                        in txn: inout WriteTransaction) throws(StoreFailure)
    /// Step 5, per room savepoint: decryption of the room's encrypted events.
    package func decryptRoomEvents(_ events: [EncryptedEventRef], room: RoomId, prepared: PreparedDecryptions,
                                   in txn: inout WriteTransaction) throws(StoreFailure) -> RoomDecryptionSummary
    /// DC's continuity-loss transaction (DC 6.8): every tracked user becomes `dirty` at once, so no share is
    /// prepared from a list that predates the loss while the skeleton is still on its way (the skeleton's own
    /// `continuity == .initial` row of 1.14 then changes nothing more).
    package func continuityLost(in txn: inout WriteTransaction) throws(StoreFailure)
}
```

To-device processing of one event:

1. `Decoded.malformed` or `.unrecognized`: kept inert by DC, skipped here,
   logged with type and hash-masked sender.
2. `m.room.encrypted` with `m.olm.v1.curve25519-aes-sha2`: no ciphertext for
   this device's Curve25519 key means not for us; `olm_seen` digest present
   means re-delivery, skipped. Otherwise decrypt: a pre-key message is tried
   against matching sessions first (V9), else an inbound session is created
   with the one-time or fallback private key; a normal message is tried
   against the peer's sessions by recency. Success commits the successor (or
   the new session plus the one-time key deletion) and the digest; failure
   records the digest and schedules channel repair (1.15).
3. The decrypted payload passes the spec's checks (lines 1781 to 1842):
   `sender`, `keys.ed25519`, `recipient`, `recipient_keys.ed25519`, and
   `sender_device_keys` when present (user, Ed25519, Curve25519 equal to the
   session key, valid self-signature). A failure discards the event.
4. Sender device resolution: the device row whose Curve25519 key is the
   session's and whose user is the event's `sender`; if none exists yet the
   evidence is `pendingDevice(curve, claimedEd25519)`, the user is marked
   dirty, and the evidence is upgraded when the list arrives. Nothing is
   dropped for lack of a device list (element-web#24682). Each session with
   pending evidence is noted in `job_mark` under its owner's job
   `e2ee.pendingEvidence.<user_nid>` (an index no drain runs), and the
   transaction that records a `/keys/query` result upgrades the noted
   sessions of every user it answered whose device now matches (provenance
   and the recorded senders of decrypted events, 1.21); at most 4,096 notes
   are read per listed user, and a note its list does not resolve moves one
   priority step back.
5. Routing by inner type:

| Type | Effect in the same transaction |
|------|-------------------------------|
| `m.room_key` | The single merge upsert of 1.21 (provenance `direct(evidence)`, `shared_history`); re-decrypt waiting events of the session (1.20). |
| `m.forwarded_room_key` | Accepted only when an outstanding `key_request` exists for the session and the sender is an own device this Mac trusts (`OwnTrustedDevices`, 1.23); then upsert with provenance `forwarded`. Otherwise dropped and logged (C60, C70). |
| `m.room_key.withheld` | Arrives in clear, as the specification and every client send it (Fabric too, 1.18), or inside Olm. The one fact of a notice in clear that the server vouches for is its to-device `sender`, so a notice counts only for the events of that user: upsert `withheld_notice` keyed by session, `sender_nid` and channel (`via` 2 when an Olm channel carried it from the device whose key its `sender_key` names, else 1), and mark `decryption` for the session's waiting events whose `sender_nid` is that user. A notice from anyone else about someone's session (another member, a stranger) labels nothing; when that session's events are already here it is logged. A notice only names the reason shown: it never changes `undecryptable.reason`, so the key request to this account's other devices and the backup lookup go on with their retries exactly as for any missing key, and a key that arrives later decrypts the events. The reader shows `withheld(code)` over every reason that waits for a key (not over `ratchetedPastIndex` or a message at fault), from the sender's notice with the highest `via`, newest first (1.20); `m.no_olm` notices about the Olm channel name no session and change no event. |
| `m.room_key_request`, `m.secret.request` | Insert or cancel `incoming_request`; a cancellation removes the matching open request before any answer is built, so a backlog of thousands collapses before work (element-desktop#1571). |
| `m.secret.send` (Olm only) | Accepted only for an outstanding `secret_request` sent to that device; validated against published public keys (1.24); stored in `private_key`. |
| `m.key.verification.*` | Transition of the flow (1.24); unknown flow IDs follow the spec's cancellation rules. |
| `m.room_key_bundle` (Olm only) | `pending_bundle` row (1.30). |
| `m.dummy` | Nothing beyond the session update. |
| other | Ignored, logged at `debug`. |

`applyKeyMetadata` applies 1.13 and 1.14. `decryptRoomEvents` applies 1.20.
A batch is idempotent: re-applying it after a crash before commit starts from
the old state; re-delivery of committed to-device events is filtered by
`olm_seen`; key upserts and withheld notices are keyed upserts.

### 1.17 The encryption decision and `EncryptionService`

One function decides whether an outgoing room event is encrypted, for every
content type and sender path: text, media, reactions, edits, replies, call
signalling, verification (Law 18, C94). DC's room-send intent kind calls it;
nothing else can produce `m.room.encrypted` or decide plaintext. Two events
leave in clear by name (`serverReadable`): `m.room.redaction`, which servers
must read, and a reaction in its bare form (its content exactly the
annotation relation) where a message would be encrypted, DC 9.4's first
named exception (the owner's report R19); the last check before the bytes
leave reads the same form (`EncryptionDecision.goesInClear`).

```swift
/// What may happen to one outgoing room event.
package enum EncryptionDecision: Sendable, Equatable {
    /// The room is confirmed unencrypted by a complete state snapshot.
    case plaintext(confirmedBy: SnapshotRef)
    /// The room is encrypted with a supported algorithm.
    case encrypt(EncryptionSettings)
    /// Encryption state is unknown; DC fetches `m.room.encryption` and the send waits for the observation.
    case awaitState(StateNeeded)
    /// Encrypted with an algorithm Fabric does not implement: the send fails visibly, never as plaintext.
    case refuse(EncryptionRefusal)
}

/// Why an outgoing event is being encrypted; verification uses its own session (1.18).
package enum SendPurpose: Sendable, Hashable {
    /// Ordinary room events, including call signalling.
    case roomEvent
    /// In-room verification messages with one peer user.
    case verification(peer: UserId)
}

/// The encryption entry points DC's send kind uses, all inside fenced transactions.
package struct EncryptionService: Sendable {
    /// The single decision from `RoomFactsSource.encryption` (DC's sticky tri-state, backbone 5.5).
    package func decide(room: RoomId, eventType: EventType,
                        in txn: borrowing ReadTransaction) throws(StoreFailure) -> EncryptionDecision
    /// Ensures a valid outbound session (rotating it here, and only here, when a trigger of 1.19 holds or the
    /// row is marked retiring) and creates the key-share work; returns what the send must wait for.
    package func prepareShares(room: RoomId, purpose: SendPurpose, send: IntentID,
                               in txn: inout WriteTransaction) throws(StoreFailure) -> SharePreparation
    /// Megolm-encrypts the committed plaintext with exactly the prepared session; the caller commits the result
    /// with its transaction ID (E2) and the transaction's custody watermark (1.7). Never rotates and never creates
    /// a session: if the room's row no longer holds `prepared.sessionId`, or holds it marked retiring (any 1.19
    /// trigger, a boot-session change included), or a trigger no other transaction marks holds (period, shared-history
    /// boundary, deleted or newly excluded device; it marks the row retiring first), or the homeserver time is
    /// unknown, it throws `.sessionReplaced` and the send returns to
    /// `prepareShares` (attacks R1-IC-06, R1-B6, R2-INTEGRITY-12).
    package func encrypt(room: RoomId, purpose: SendPurpose, content: OutgoingContent, prepared: OutboundSessionRef,
                         in txn: inout WriteTransaction) throws(EncryptFailure) -> EncryptedContent
}

/// The session a send's shares were prepared for; stored in the send's payload. The retiring mark is the single
/// way a session stops being usable, so the reference needs nothing besides the session ID.
package struct OutboundSessionRef: Sendable, Hashable, JSONCodable {
    /// The Megolm session ID (public).
    package let sessionId: MegolmSessionId
}

/// Why the encrypt step did not produce ciphertext.
package enum EncryptFailure: Error, Sendable, Equatable {
    /// The room's outbound session changed or is retiring since `prepareShares`; prepare again.
    case sessionReplaced
    /// Storage failed (backbone 5.2).
    case store(StoreFailure)
}

/// The outcome of preparing key shares for one send.
package enum SharePreparation: Sendable, Equatable {
    /// The send may encrypt with `session` after these intents succeed (mustSucceedFirst); the policy outcome is
    /// stored on the send.
    case ready(session: OutboundSessionRef, dependencies: [IntentID], outcome: PolicyOutcome)
    /// Prerequisites are pending; the send stays in `awaitObservation`.
    case waiting(ShareWait)
    /// The trust policy blocks the send until the user acts (C69).
    case blocked(PolicyBlock)
}
```

| `RoomFactsSource.encryption` | Decision |
|------------------------------|----------|
| `encrypted(settings)`, algorithm `m.megolm.v1.aes-sha2` | `encrypt` |
| `encrypted(settings)`, algorithm `unknown(raw)` | `refuse(.unsupportedAlgorithm(raw))` |
| `unencrypted(confirmedBy:)` | `plaintext` |
| `unknown(reason)` | `awaitState(.encryptionState)` |

Event types: message events are encrypted; `m.room.redaction` and state
events are not (servers must read them); `m.relates_to` is copied into the
cleartext of `m.room.encrypted` (S7). DC's state is sticky: once
`encrypted`, a later absence of the state event never yields `unencrypted`
and shows a warning (backbone 5.5, C62, C86).

Prerequisites of `prepareShares`, each a stored wait reason the send shows:

| Wait (`ShareWait`) | Ends when | Bound |
|--------------------|-----------|-------|
| `gateUnconfirmed` | identity gate `confirmed` (1.7) | the gate's intent; offline sends wait anyway |
| `ownMembershipPending` | DC's store shows our `join` (C35) | DC's observation deadline |
| `membersIncomplete` | DC's member list `complete(asOf:)` for the room, and no state refresh pending after a `state_after` that lagged its own timeline (DC 6.10, CR-W6-21) | DC's member fetch, or the refresh |
| `deviceListsQuerying(users)` | every recipient user `fresh` | 10 s; then users with a stale list are shared with their known devices, and users with no list get a `deferred_recipient` row plus an `m.room_key.withheld` `m.no_olm` notice sent to all their devices (`*`), visible on the message; when their list arrives, `key_share` rows are created for their devices from the recorded index. The room and other rooms never wait on a dead server (C31). |
| `olmSessionsClaiming(devices)` | sessions exist or devices are `noKeysAvailable` | 10 s; then remaining devices move to `withheldRetrying` with an `m.no_olm` notice and are shared later from their `from_index` |

Recipients are DC's `joined` members plus `invited` members when history
visibility is not `joined` (the spec's rule for who may read the event),
computed from a complete member list. Fabric's own membership changes are
applied to that list immediately by DC (Law 16), so the first message after
creating a DM or inviting someone includes them (C38).

### 1.18 Key distribution outbox, sharing policy and withheld

Per (outbound session, recipient device) the `key_share` row moves:

```
pending ──Olm encrypt in a local step, ciphertext committed in a sendToDevice intent──▶ encrypted(batch)
encrypted ──PUT succeeded──▶ sent
pending ──policy excludes / no Olm session possible──▶ withheld(code) ──notice intent──▶ (notice sent, state stays withheld)
pending ──bounded wait expired──▶ withheldRetrying(m.no_olm notice sent) ──session claimed or list arrived──▶ pending
```

The room event's send intent depends (`mustSucceedFirst`) on every
`sendToDevice` intent that carries a share or a withheld notice for a
recipient of the session it uses. So the event is never sent before its keys are sent or
withheld (C39), the link survives restarts because both are rows, and a
failing share is a visible send state ("encrypting for 3 devices, retrying"),
never a log line (element-web#23792). Encrypted pending events keep their
plaintext in DC's outgoing record; the local echo never goes through the
decryptor (element-web#27334).

```swift
/// Which devices receive room keys (account setting with a per-room override).
package enum SharingPolicy: Sendable, Equatable {
    /// Cross-signed devices of users with an identity, all devices of users with no identity.
    case crossSignedOrIdentityless
    /// Only devices cross-signed by their owner (the spec's recommended default, line 54; the account default).
    case crossSignedOnly
    /// Only devices of users this account verified, cross-signed by them.
    case verifiedUsersOnly
    /// Every device of every member, verified or not (never the default; store version 12).
    case allDevices
}

/// The stored result of the policy for one send (C69).
package enum PolicyOutcome: Sendable, Equatable {
    /// Every recipient device receives the key.
    case allDevices
    /// Keys are withheld from these devices with these codes.
    case withheldFrom([WithheldDevice])
}

/// Why a send waits for the user (the send parks `blockedByPolicy` and holds its room lane).
package enum PolicyBlock: Sendable, Equatable {
    /// A user the account verified now has a different master key.
    case verifiedIdentityChanged([UserId])
    /// A pinned (unverified) identity changed and the change is not acknowledged (spec lines 44 to 53).
    case identityChangeUnacknowledged([UserId])
}
```

The account default is `allDevices` (owner decision of 2026-11-19).
Every eligible device of a room recipient gets the key, including devices
that are unsigned by their owner's identity. Settings and room overrides
can explicitly choose `crossSignedOnly`, `crossSignedOrIdentityless` or
`verifiedUsersOnly`. `StoredSharingPolicy` reads the room override, then the
account choice, then the default, in the share transaction. A verified
identity change pauses the send while the user reviews it. The setting
is written by `SharingPolicyCommand`.
The views
follow it through `SharingPolicyModel`. A policy change re-evaluates every
active outbound session at its room's next `prepareShares`, which plans
under the new policy: a device that may hold the key and no longer qualifies
rotates the session (`recipientNoLongerQualifies`), and a device withheld
with `m.unverified` that now qualifies gets a `pending` share from the first
index it was refused (`ShareReconciler`, store version 12).

Catch-up (version 12). A device refused with `m.unverified` that qualifies
later, because the choice was widened or its owner cross-signed it, gets every
session this Mac still holds that refused it, the room's active one and the
replaced ones `retired_outbound` keeps for it, from the first index it was
refused, so the messages it could not read become readable there without being
sent again. Until version 12 it got the active session from the next index
only, and never the earlier messages. That was safe but wrong for the case the
owner met: a person who verifies a new phone, or a sender who widens the
choice, expects the conversation to become readable on that phone, and what
the device is let in to now is exactly what it was refused for, so nothing is
given that the current choice would not give. What can change a verdict marks
the user in `share_catch_up`: a device list answered for them
(`DeferredShareWake`), a pin of theirs verified (`IdentityPins.markVerified`),
the choice changed (`SharingPolicyStore`: the account's marks every user with a
refused share, a room's the users refused in that room). Once per sync batch
(`CryptoIngest.applyKeyMetadata`) `ShareCatchUp.pass` takes the oldest marks
and queues one `e2ee.completeShares` intent per session, the late-share step a
send and a repaired channel use, at most 20 sessions per pass (`sessionsPerPass`;
each completion sends at most one to-device request per device), so a busy
account catches up over a few sync batches and a sync never carries a large
burst. The completion plans as the room's next send does, so a device that left
the room, or still does not qualify, gets nothing, and its share stays withheld.
A session is queued once per (user, session) and process, so a device that
never qualifies is not asked about in a loop, and a mark goes once every
session of its user was queued. One share per (session, device) holds: the
`key_share` row moves `withheld` → `pending` → `encrypted` once, and the
`withheld_share` record goes, its `from_index` covered. A replaced session
that refused a device is kept in `retired_outbound` for the seven days 1.19
keeps any owed session, then goes with the refusal unhealed.

The rule of what a refused device gets later (confirmed by the lead, 2026-11-17;
the withheld record, `withheld_share`, follows it: a device's row goes once a
late share covers every message it was refused). When a device that was
refused as unverified (`m.unverified`) later qualifies, it gets, for every
session this Mac still holds that refused it (the room's current session, and
any replaced session, kept for at most seven days), the key from the first
message it was refused onward: every message sent while it was a recipient and
refused, never anything earlier, and never a message older than seven days (a
session reaches back only while it was created within `ShareContext.reach`, a
week, on the homeserver's clock; past that, or while the server's time is
unknown, a late share starts at the next message, as before version 12). The
rule is the same for all three ways in: the person widens the choice (for the
account or for this conversation), the device's owner verifies it, or the
person is verified. It gets the keys only if, when the late share runs, it
qualifies under the choice in force then, is in the room by its current
members, and no changed identity is blocking sends. It must not get them: a
device that became a recipient after a message was sent (its first message is
the one it was first planned for); a member who left (the late share plans
for the room's current members); a device refused for any reason other than
being unverified (the catch-up only looks at `m.unverified`; a device told "the
key follows" with `m.no_olm` and a person whose devices had not arrived keep
their rule, the key from their own first message); a device its server listed
wrongly, never, under any choice. A member who left and rejoined is caught up,
from a session kept from before they left, on the messages sent while they
were in the room and refused, and on nothing sent while they were out: the
session was replaced at their leave, and the sessions of the time they were out
never had them as recipients (`aMemberWhoLeftAndRejoinedIsCaughtUpOnWhatTheyWereRefusedWhileInAndNothingSentWhileOut`).
Widening the choice says so where it is made: "If you let more devices in,
devices that were left out will also be able to read your messages from the
last 7 days." (DESIGN 3.13, 3.24.6); verifying a device or a person needs no
such line, since the catch-up is what the person asked for.

A blocked send parks with `ParkReason.blockedByPolicy`, keeps its
place in the ordered room lane with the users named, and later sends wait
behind it (C69, element-x-ios#3473); acknowledging the change or verifying
unparks it. The transaction that settles the pin does the unparking:
`PinCommandHandler` (`e2ee.pin`, `acknowledgeChange`) after
`IdentityPins.acknowledge` (the command names the master key the held message's
row read, `HeldPerson.master`, and a pin whose key changed again since is left
changed and the send held: the user accepts the key they were shown, never a
newer one, `BlockedSendReleaseTests`, the audit's C-10), and `VerificationService`'s `verifyPeerMaster`
effect after `IdentityPins.markVerified`, each call
`BlockedSendRelease.release(in:)`, which reopens (`IntentControl.reopen`) every
intent parked `blockedByPolicy` on a room or call lane whose room's recipients
no longer meet a pin block, by the same rule `prepareShares` parks on
(`SharePrerequisites.pinBlock`). A send another user's change still blocks stays
parked, so its not-sent alert (PN 1.7.3) is neither withdrawn nor raised again;
a room whose member list is not known complete proves no block, so its send is
reopened and decides again in `prepareShares`. Nothing about the block is stored
besides the park: the lane names the room. Withdrawing a verification blocks
nothing and releases nothing. Withheld notices are sent once per (session, device) as
plaintext `m.room_key.withheld` with codes `m.unverified`, `m.blacklisted`,
`m.no_olm`, `m.unauthorised` and `m.history_not_shared` (S8); `m.no_olm` cannot go
any other way, and other clients send theirs in clear too, so a receiver can
trust only the to-device `sender` the server attaches. On receipt a notice names the
reason of its own sender's messages only, and never stops the key request or the
backup lookup (1.16 routing table, 1.20). A policy change
re-evaluates every active outbound session: newly allowed devices get
`pending` shares from the index they were refused (the catch-up above serves
the room's other held sessions); newly excluded devices force rotation. Verification never depends on the policy: in-room verification
events use a dedicated outbound session, rotated after the flow, shared with
every device of both users (spec lines 606 to 612, element-web#13656).

### 1.19 Outbound Megolm lifecycle

An active session is replaced at the next `prepareShares` when any holds.
Every trigger marks the row `retiring` in the transaction that observes it,
and the `retiring` mark is the single state that makes a session unusable, so
a send waiting between `prepareShares` and `encrypt` fails `sessionReplaced`
and re-prepares whatever the trigger was; `encrypt` itself never replaces a
session. Some triggers are marked eagerly by the transaction that applies them
(the boot-session change, a leave or limited non-join, the message limit). The
others no transaction marks (time passing, a deleted or newly excluded device,
a history visibility change), so `encrypt` observes them in its own
transaction (`PreparedSessionCheck`, with the tests `prepareShares` applies);
when one holds it marks the row `retiring` there and throws `sessionReplaced`.
When the homeserver time is unknown, `encrypt` throws `sessionReplaced`
without marking, because the period cannot be checked:

| Trigger | Source |
|---------|--------|
| `messages ≥ rotation_period_msgs` (default 100) | spec |
| server-time estimate ≥ `created_at + rotation_period_ms` (default 604,800,000) | spec; server time, E9 |
| a boot-session change (the first acquisition of a boot session marks every row `retiring` in its transaction) | rollback containment (1.7) |
| DC reports a leave, kick or ban, or any non-join membership in a `limited` batch, since creation; a departure only the timeline of a lagging `state_after` carries counts too, though the member index keeps the block's membership (DC 6.10) | S5 via `applyMembershipChanges` |
| a recipient user's device became `deleted` or newly excluded by policy | spec, 1.18 |
| history visibility changed across the `shared_history` boundary | S5 |

Creation inserts the own inbound copy (provenance `ownOutbound`, matching
`shared_history`), stores the index-0 key for late shares, and creates
`pending` shares for current recipients with `from_index` equal to the next
index. Each encryption advances the ratchet and commits the successor with
the ciphertext and transaction ID before the request can be issued (E2,
BB-A12); only the owner can call `encrypt` (backbone 3.4), so no second
process can reuse an index (C41).

Replacement keeps what is owed (module version 10): when the replaced session
still owes a device its key (a share `pending`, or `withheldRetrying` after an
`m.no_olm` notice that said the key follows), has deferred recipients, or
refused a device with `m.unverified` that may qualify later (version 12, the
catch-up of 1.18), it is
copied into `retired_outbound` (its ratchet for the signing key and its
index-0 key, sealed under that table) and those rows stay; every other row of
it goes. `e2ee.completeShares` serves a retired session to exactly the devices
it still owes that qualify now, never to a later member, each from its
recorded `from_index`; any completion of a room serves the room's current
session and every retired one, since one claim may be the only channel a
device gets. A retired session goes once nothing is owed (the owed shares are
encrypted into their to-device requests, which go out by their own retries,
or dropped because their device no longer qualifies) and, undelivered, at the
room's first replacement a week after it was retired. A deferred recipient's
list arriving wakes the retired sessions that wait for it too
(`DeferredShareWake`). Before version 10 a replacement (a restart, a leave,
100 messages, a week) deleted the owed rows and the index-0 key, and the
device told "the key follows" never got it (the audit's A-1).

### 1.20 Decryption, replay guard, undecryptable index and late keys

Pipeline (backbone 2.1, 2.2 step 5):

```
prepare stage (owner, reader snapshot at StoreVersion v, @concurrent per room)
  DecryptionService.preDecrypt: inbound session lookup → Megolm.decrypt (V4) → payload validation
  result: PreDecryption { event, observation: .found(rowVersion) | .absent, outcome }
batch transaction, room savepoint
  .found(v) unchanged → apply outcome; changed (a better copy or a new session arrived in step 2) → decrypt again here
  .absent → look the session up again inside the transaction (an import or backup fetch may have committed
            between v and now, attack R1-B15); found → decrypt here; still absent → undecryptable row
  index-use check → decrypted_event | undecryptable row → mark `decryption` (.event, .room)
```

Megolm inbound state is immutable between merges, so decryption itself needs
no writer; only the index-use insert and the result rows do. Decrypted
payloads are persisted sealed, so a cold start performs zero Megolm
decryptions for events already decrypted (C74, element-web#13266).

Every path decrypts in the transaction that stores the event (DC 7.3 step 5,
CR-W6-6): the sync batch through `CryptoIngest.decryptRoomEvents`, and DC's
writes outside the stream (`/messages` pages, `/context` islands, fetches by
ID, `/relations` and thread pages, and the events bundled in any response)
through `DecryptionService.decryptRoomEvents` with nothing prepared. Each
encrypted event therefore leaves its storing transaction with a
`decrypted_event` or an `undecryptable` row; an event with neither would never
be found by late keys, which look waiting events up through `undecryptable`
alone. Every such path decrypts through the owner's service over the owner's
sources (stored events, membership at the event, the ledger's relevance, the
backup's state): whichever process or line stores an event, it gets the same
reason, key request and priority, and a re-stored event never overwrites a
reason another path recorded with a less certain one. The lease's pagination
controller (`AccountRuntime.paginationController`, kept by the app's timelines
and `FabricHost`'s `paginate` line) and its loader of events by ID
(`AccountRuntime.eventLoader`, kept by the app's timelines and thread list) are
built over the lease's own service for that reason (CR-W6-7, CR-W10-7).

Payload validation (every path: sync, `/messages`, `/context`, `/relations`,
bundled aggregations, thread summaries): the plaintext must be an object with
string `type` and object `content`; its `room_id` must equal the container's
typed `RoomId` passed by DC from the request path or sync section, else
`invalid(.roomMismatch)` (element-web#22094); the Megolm signature must
verify; the session's `sender_user_nid` must equal the event's `sender`, and
when it does not (a bridge bot encrypting for its users) the event decrypts
with the authenticity `otherUsersDevice(owner)` and the warning the spec
requires, but only if the creator device is cross-signed by its owner (spec
lines 81 to 91); otherwise it is `invalid(.senderMismatch)`. The warning is
shown wherever such a message is: on the transcript (W14.5) and on its
notification (PN 1.7.10, CR-W7-22: "Unconfirmed sender, via" the owner's user
ID). A message whose authenticity is `notCrossSigned` is never shown in a
notification or a room-list preview: both say the sender sent a message from
an unverified device (owner decision 16, answer 5; PN 1.7.10, ES 1.8.4). `m.relates_to` inside the payload is
removed; the cleartext copy is authoritative (S7). A redacted event never
enters the decryptor, and DC's redaction step calls
`DecryptionService.eventRedacted`, which deletes the event's
`decrypted_event` and `undecryptable` rows in the same transaction, so no
plaintext of a redacted event survives (C90).

Replay guard: `megolm_index_use(session_nid, index) → event_digest`, where the
digest is the first 8 bytes of SHA-256 over the event ID. A second event with
the same (session, index) and a different digest is `duplicateIndex` and
logged at `error`; the same event decrypted again (re-delivery, `/context`,
re-decryption) has the same digest and is not a replay, and an edit has its
own index, so it never collides with its original (element-web#12855,
matrix-ios-sdk#1408). The table holds no `event_nid`, so it never keeps an
`event_ref` row alive (DC 16, attack R2-PERFORMANCE-07). Its residue under
eviction is bounded by the retained events: DC's eviction chunk calls
`DecryptionService.eventsEvicted(sessionIndexes)` in the same transaction,
which deletes the evicted events' `decrypted_event` rows and their
`megolm_index_use` rows (found through `decrypted_event.session_id` and
`message_index`, and `inbound_megolm.session_id`), and never touches
undecryptable rows. The stated consequence: replay detection covers retained
events only. A different event that reuses the index of an evicted original is
not flagged when it arrives, but the original is not shown, and if a later
page brings the original back it is the one flagged against the retained
event. A digest collision (2^-64 per pair) can only make a replay look like a
re-delivery, never the reverse. A forgotten room's chunk calls
`eventsForgotten`, which also deletes the undecryptable rows (its history goes
whole). Events a fetch outside the stream placed or stored (a `/messages` page,
a `/context` island, a fetch by ID) are decrypted in the fetch's transaction by
`decryptFetched` with the stored sessions, exactly as step 5 decrypts a sync
batch's, so an evicted page that comes back decrypts locally (DC 16;
CR-W12-11).

```swift
/// Why an event cannot be read now (backbone 5.5: closed enum, `unknown` last).
package enum UndecryptableReason: Sendable, Equatable {
    /// The session is unknown and the event is newer than this device and our join.
    case keyNotYetReceived
    /// The event predates this device (`device_since`) and no copy of its session is held.
    case sentBeforeThisDevice
    /// We were not joined when it was sent, or history visibility excluded us.
    case sentBeforeJoin
    /// The sender withheld the key with this code.
    case withheld(WithheldCode)
    /// A trusted backup exists; a fetch for this session is pending.
    case awaitingBackup
    /// The backup copy of the session was found but cannot be used.
    case backupCopyUnusable(BackupImportFailure)
    /// The held copy starts after this event's index.
    case ratchetedPastIndex(firstKnown: MessageIndex)
    /// The sender device's Olm channel to us failed recently; repair is running (1.15).
    case olmChannelBroken
    /// Another event already used this session index.
    case duplicateIndex
    /// The ciphertext or the decrypted payload failed validation.
    case invalid(DecryptionInvalidity)
    /// Not `m.megolm.v1.aes-sha2`.
    case unsupportedAlgorithm(EncryptionAlgorithm)
    /// None of the above can be established from the data held.
    case unknown
}
```

The reason is computed by `UTDClassifier`, a pure function of: the held copy's first index; DC's
`membershipAt(event)` (our membership and history visibility when the event
was sent); `identity_binding.device_since`; backup trust and enablement;
recent channel failures for the sender device. A withheld notice is no fact
of the classifier: it never changes what the event waits for or how the key is
asked for. `UndecryptableStore` reads, over the recorded reason of an event that
waits for a key, the notice that the event's own sender sent about its session
(the creating device's Olm channel first, then the newest in clear) and shows
`withheld(code)`; `ratchetedPastIndex` and the reasons of a message at fault keep
their own, and the asking overlay (`askingOtherDevices`) never hides the
notice's reason, since the request goes on behind it. A row shows DESIGN
3.8.3's two forms (the owner's report of 2026-11-17, who read "Asking your
other devices for this message's key…" on every screenful of history as
something wrong): only while something under way can still bring the key
(the session's first request and its answer window, read as
`askingOtherDevices` for the first request only; a backup restore or fetch
outstanding, `awaitingBackup`; a channel repair, `olmChannelBroken`) the
waiting row, "Waiting for this message…", and nothing else. Once those ran out
(waiting ends, the lead's decision of 2026-11-17) "Unable to decrypt · " and a
short reason, with Why?, a popover holding the full sentence and the one fix
the account has (Restore from Recovery Key… while key storage exists and this
Mac does not hold all its keys, Verify This Mac… while it is unverified); the
timer's later asks (1, 6 and 24 hours) go on silently, and a key that comes
at any time still decrypts the message. A withheld notice ends the waiting at
once with its reason. A message
from before this device says only "Sent before this Mac"; one line per
conversation, under the newest such message, says what may bring those keys
with that fix (`HistoryKeysLine`). Only definitive outcomes are recorded: a storage error
during decryption rolls back the room savepoint (backbone 2.7) and is never
written as a reason (element-web#14174).

Late keys (Law 4, C87 for decryption). Every path that delivers a copy of an
inbound session (to-device `m.room_key`, accepted forwards, backup fetch and
restore, import, key bundles, retired-store salvage) runs, in the same
transaction and also when the merge keeps the stored copy unchanged ("equal or
higher"), `SELECT event_nid FROM undecryptable WHERE session_id = ?`, so a
waiting event can never be left behind by a copy that changed nothing. Up
to 200 waiting events decrypt in that transaction in total, across all keys
the transaction imports (a batch of forwarded keys or a backup page shares the
one cap, so 400 keys cannot cost 80,000 decryptions on the writer); events
that `NotificationRelevance` marks as candidates come first. The rest become a
`redecrypt_mark` drained by `e2ee.redecrypt` in chunks of 100 events (a count, 1.33) ordered by
priority (the room shown in `CommitContext.attention`, then notify
candidates, then rooms whose summary shows the event, then the rest). Each
chunk marks `decryption` for the events it resolves, and every consumer
(timeline, room summary, unread counts, the notification ledger, search
marks, thread summaries, reply quotes, pinned events) declares `decryption`
as an input (backbone 2.3). No consumer decrypts by itself, so there is no
per-view re-decryption to forget (matrix-rust-sdk#4189 to #6133). Because
recording a failure and inserting a key both happen under the single writer,
a key can never slip between "failed" and "recorded" (element-web#5001). A
key received by the agent is decrypted by the agent in its own transaction,
and the app sees the result through the cross-process commit watcher
(matrix-rust-sdk#4445 cannot occur). A backup state change re-runs the
classifier for the affected rows without decrypting; a withheld notice only
marks its sender's waiting rows for redrawing.

### 1.21 Inbound session store: merge and provenance

```swift
/// Where a copy of a Megolm session came from; authenticity derives from it (C60).
package enum SessionProvenance: Sendable, Equatable {
    /// `m.room_key` over an Olm channel from this device.
    case direct(DeviceEvidence)
    /// Created by this device.
    case ownOutbound
    /// Forwarded by an own, cross-signed device in answer to Fabric's request.
    case forwarded(by: DeviceEvidence)
    /// Received in a history bundle from the inviter (S6).
    case historyBundle(inviter: UserId)
    /// Restored from the server-side backup (unauthenticated by design until MSC4048).
    case backup(BackupVersion)
    /// Imported from a key export file or a retired store.
    case imported(ImportSource)
}
```

Merge rules, applied by the single upsert used by every path:

| Case | Result |
|------|--------|
| No row | Insert. |
| New copy's embedded signing key or sender identity key differs from the row | Reject, `fault` log (two different sessions under one ID is forgery). |
| New `first_index` lower and its ratchet advanced to the stored `first_index` equals the stored ratchet | Replace the ratchet, `first_index` and `capability`; reset `backed_up_gen` to `NULL`; re-decrypt waiting events (1.20). |
| New `first_index` lower but does not connect | Reject, `fault` log, unless the row below applies. |
| New `first_index` equal or higher | Keep the ratchet (a worse copy never replaces a better one, hydrogen-web#116). |
| A `direct` copy whose ratchet does not connect with a stored copy nothing authenticated (`backup`, `forwarded`, `historyBundle`, `imported`), at any index | Replace the ratchet, `first_index`, `capability`, `claimed_ed25519` and `provenance` with the direct copy's; `fault` log naming the replaced copy's provenance; every `decrypted_event` of the session goes back to waiting for its key (its index use released) and is decrypted again in the same transaction or by `e2ee.redecrypt`, so a message keeps nothing the replaced copy gave it. A stored copy that is not authenticated may have been written by the server (the session ID and signing key are on every message; the ratchet is anything it likes): if such a copy arrived first and still blocked the creator's own key as "disjoint", a server that held back Bob's `m.room_key` and answered the backup fetch with a forged entry would leave his messages unreadable for good. An authenticated stored copy is never replaced this way. |
| Provenance | `provenance` keeps the most authentic seen: it upgrades to `direct` only when a direct `m.room_key` arrives whose ratchet connects with the stored one at its index, which turns history decrypted from backup into authenticated history (element-web#14323). It never downgrades. Every upgrade, by the merge or by a device list resolving pending evidence (1.16 step 4), marks `trust` at the session owner's user scope, so readers re-compute authenticity (1.23). |
| `shared_history` | The direct copy's flag wins when one exists; otherwise the flag of the copy that gave the capability. |

### 1.22 Key requests and forwarding

- Outgoing: a UTD with reason `keyNotYetReceived`, `sentBeforeThisDevice` or
  `ratchetedPastIndex` gets one `key_request` row per session (deduplicated:
  a sent request, or a pending one whose `e2ee.requestKey` intent is still
  live, stands; any other row reopens with a new request ID)
  when no trusted backup exists or the backup fetch answered "not found". The
  `e2ee.requestKey` intent waits 10 s for the key to arrive by observation
  (none for a session with a message of a conversation on screen, recorded
  with the focused priority: it is asked at once, the owner's report of
  2026-11-17), then sends `m.room_key_request` only to the own devices this Mac trusts
  (`OwnTrustedDevices`, 1.23; spec note, lines 1345 to 1350). The arrival
  of the key from any source cancels with `request_cancellation`. Requests
  are never sent to other users (matrix-js-sdk#2982).
- History fetched for search (`HistoryKeyRequests`, `e2ee.historyKeyRequests`):
  a message of a page committed with origin `pagination(_, .searchBackfill)`
  does not ask at once. Where the usual path would ask (the backup's on-demand
  fetch would start, or a request would open), its session is queued as a
  `job_mark` of `e2ee.historyKeyRequests` at minus the message's time, and the
  message's undecryptable reason is recorded as usual. `KeyRequestStore.asking`
  reads a queued session as asked for, so the row says "Waiting for this
  message…" (DESIGN 3.8.3), never "Unable to decrypt" while the request only
  waits its turn. The job takes at most ten sessions a minute (this process's
  count, from its clock), newest first, and decrypts each session's waiting
  messages again in its own transaction, where the usual path asks; from then on
  the message waits through its first request's answer window and then says why,
  and the later asks follow `KeyRequestRetries` below. With no mark, or the
  minute's ten spent, it is drained and holds no timer; the next commit wakes it.
  A page the person scrolls to, a permalink, a thread or a notification gap fill
  asks at once as before.
- Asking again (`KeyRequestRetries`, the owner's timer of every member account,
  pace `KeyRequestPace`): a request that went unanswered (`sent`), could not be
  sent (`cancelled`), or whose intent ended before it went out (`pending` with no
  live intent), for a session still unreadable as `keyNotYetReceived` or
  `ratchetedPastIndex`, is opened again with a new request ID 1 hour after the
  timer first saw it settled, then 6 and 24 hours after each ask, and never again
  by the timer: another own device may get the key later from its own restore or
  a forward. `asks` and `asked_at` (homeserver time) are stored, so a relaunch
  neither repeats an ask nor restarts the steps; rows of an upgraded store are
  stamped at the first pass and count as asked then. At most 20 sessions are
  asked in one tick, ticks at least a minute apart, most urgent message first; a
  request asked again keeps a wake at its next step even before it settles. While
  nothing is due, after the last step, and while this Mac cannot ask (unverified,
  or no other trusted own device), no timer exists. `sentBeforeThisDevice` is not
  on this pace: it is asked when first seen and again when this Mac or another own
  device becomes verified (`KeyReRequests`).
- Incoming: answered by the coalescing job `e2ee.answerRequests` from open
  `incoming_request` rows: a requester device of our own user that this Mac
  trusts (`OwnTrustedDevices`, 1.23) gets `m.forwarded_room_key` exported at our
  first index (with the `withheld` object when the key had been withheld);
  an unverified own device gets `m.room_key.withheld` with `m.unauthorised`;
  other users get nothing. A forward or a secret sent over Olm counts as
  given only once it left: the request is `answering` with the to-device
  intent that carries it, the send marks it `answered`, and one whose intent
  ended without it leaving (no Olm session to the requester, the requester
  no longer trusted when it was to leave, the intent failed) is marked
  `undelivered` by the next pass of `e2ee.answerRequests`; the same request
  delivered again opens again. A cancellation that arrives while a request is
  answering closes it, and the send then carries nothing
  (`AnswerDeliveryTests`; the audit's S-5).
- Accepting forwards: only for an outstanding request, only from an own
  device this Mac trusts, only over an authenticated Olm channel (1.16).
- A guest account (1.36) neither sends nor answers key requests. It has one
  device (nothing can sign a guest in elsewhere, T5) and no self-signing key,
  so no device qualifies as a recipient of its requests, and every request
  that reaches it comes from another user, who gets nothing. Its owner
  therefore creates no `key_request` row and no `e2ee.requestKey` intent for
  an undecryptable event (the guest profile's key-request policy is `none`),
  and `e2ee.answerRequests` closes its `incoming_request` rows without
  sending anything. 1.36 lists what a guest's undecryptable events can still
  recover from.

### 1.23 Trust: cross-signing graph, identity pins and message authenticity

Trust is never stored as a computed shield. `TrustGraph` evaluates it at read
time from stored inputs (device rows, cross-signing keys, pins, private keys,
session provenance, sender evidence), so a change to any input (a
verification, an identity change, a deleted device, a better key copy) shows
in the next read; readers re-query on `trust` or `decryption` change records
(Law 4; backup report modes 5 and 10; verification report mode 5). The timeline
is such a reader: each decrypted row's `EventHeader.authenticity` comes from
`TrustReader.authenticity` in the window's snapshot, and the window re-reads on
any `trust` mark (ES 1.8.5, CR-W14-41).

Own devices (C64). The server publishes this account's master and
self-signing keys, so a signature by them proves nothing until this Mac trusts
the master key by its own record: it holds the master private key that derives
it, or a `verified` pin on it, which only a verification whose MACs covered it,
an unlock that opened the master key from secret storage, this Mac's own upload
or a retired store of this Mac writes (`TrustGraph.ownMaster`). Holding the
self-signing private key is no evidence: a server can publish a master key of its
own that signs this Mac's self-signing key. `OwnTrustedDevices` is the one
answer to "is this own device trusted": listed, with the keys first seen for its
ID, cross-signed by the stored self-signing key, under a master key `ownMaster`
trusts. Every path that sends a secret or a forwarded key to an own device,
asks one for keys, accepts a forward from one, counts its signature on a backup
version, or asks whether this device is verified asks it. A master key the
server changed without this Mac (a reset elsewhere, or keys the server made)
turns the pin `changedUnacknowledged` or `verifiedThenChanged`, the own identity
reads `identityChanged`, and until the person verifies again no own device is
trusted: acknowledging the change pins the new key without trusting it. The
devices a new device can verify with (`TrustGraph.verifiers`) are candidates,
listed and cross-signed by the published self-signing key: a device not
verified yet trusts no master key, and nothing is sent to a candidate on that
basis.

```swift
/// This account's own cross-signing state (backbone 5.5).
package enum OwnIdentityState: Sendable, Equatable {
    /// Own `/keys/query` or secret-storage account data not loaded yet: no prompt is shown.
    case loading
    /// No master key is published: cross-signing is bootstrapped silently (1.28).
    case noIdentity
    /// The identity exists and this device is not signed by it; the options are computed together.
    case thisDeviceUnverified(VerificationOptions)
    /// This device is signed by a self-signing key that a trusted master key signed.
    case verified
    /// The published master key differs from the pinned one (reset elsewhere or attack).
    case identityChanged(IdentityChange)
}

/// Another user's identity as pinned on first sight (verification report mode 7).
package enum UserIdentityState: Sendable, Equatable {
    /// The user publishes no master key.
    case noIdentity
    /// Pinned on first sight, not verified.
    case pinned
    /// Verified by this account: a verification on one of its devices MACed their master key. When that device holds
    /// our user-signing key the key signed it and the signature was read back (1.24 step 1); a device without it (a
    /// guest, 1.36, or a member device that does not hold the key yet) keeps the pin on this Mac, and the account signs
    /// it once a device holding the store holds the key (`heldVerificationsSigned`, 1.12).
    case verified
    /// The pinned identity changed and the change is not acknowledged.
    case changedUnacknowledged
    /// A verified identity changed.
    case verifiedThenChanged
}

/// How much a decrypted message can be trusted; computed at read time.
package enum MessageAuthenticity: Sendable, Equatable {
    /// Direct session from a device cross-signed by a verified user (or an own verified device).
    case verified
    /// Direct session from a device cross-signed by a pinned, unverified user.
    case crossSignedUnverifiedUser
    /// Direct session from a device of a user who publishes no identity (legacy client).
    case identitylessDevice
    /// Direct session from a device its owner did not cross-sign; collapsed with a warning (spec line 68).
    case notCrossSigned
    /// Session from backup or import: authenticity cannot be guaranteed.
    case unauthenticatedSource(SessionProvenance)
    /// Session received in a history bundle: "keys shared by" the inviter (S6).
    case sharedByInviter(UserId)
    /// The sending device no longer exists; the recorded keys identify it.
    case deletedDevice(DeviceEvidence)
    /// The session belongs to another user's device (bridge impersonation warning).
    case otherUsersDevice(UserId)
    /// The sender's identity changed after this message was received.
    case senderIdentityChanged
}
```

`OwnIdentityState` stays `loading` until the first own `/keys/query` is
applied and DC reports secret-storage account data loaded; the verification
prompt and its options (other own devices that can verify, recovery present,
reset) appear together from loaded data, never trickling in
(element-x-android#5521). An own identity change switches the state
immediately, without restart (element-x-ios#3717). Device IDs equal to a
cross-signing public key make verification refuse with a warning (spec
lines 1136 to 1148).

### 1.24 Verification, self-verification and secret sharing

Each flow is a persisted state machine keyed by `transaction_id` (to-device)
or request event ID (in-room). The transition function is pure and total:

```swift
/// One verification flow's phase (persisted sealed; the ephemeral SAS key survives a handover).
package enum VerificationPhase: Sendable, Equatable {
    /// A request was sent or received; the user has not accepted.
    case requested(RequestInfo)
    /// Both sides are ready; common methods are known.
    case ready(ReadyInfo)
    /// SAS started; the accept commitment is pending or held.
    case sasNegotiating(SasNegotiation)
    /// Both ephemeral keys exchanged; the SAS is shown.
    case sasComparing(SasDisplay)
    /// The user confirmed; our MAC was sent; the peer MAC is pending.
    case sasConfirmed(SasConfirmation)
    /// QR shown or scanned; reciprocation pending.
    case qrExchanging(QRExchange)
    /// The user's scan, or the peer's reciprocate, waits for the peer device's keys a due `/keys/query` may list (CR-W7-28).
    case qrHeld(HeldQR)
    /// MACs or the QR check passed; signature uploads are being confirmed by read-back.
    case confirmingSignatures(PendingSignatures)
    /// Self-verification: secrets were requested from the verified device.
    case awaitingSecrets(PendingSecrets)
    /// Terminal.
    case done(VerificationResult)
}

/// The terminal result shown to the user (E6, E7).
package enum VerificationResult: Sendable, Equatable {
    /// Keys verified, signatures visible in `/keys/query`, secrets validated (self-verification).
    case verified(VerifiedSubjects)
    /// The peer is verified but secrets did not arrive; "retry transfer" needs no new SAS (C68).
    case verifiedWithoutSecrets(missing: Set<SecretName>)
    /// Cancelled by either side with the spec code; a cancel of this device carries its cause (CR-W7-23).
    case cancelled(by: CancelParty, code: CancelCode)
    /// No progress within 10 minutes, 10 minutes since the flow began, or an unanswered request past its prompt
    /// deadline (S9, CR-W7-25).
    case timedOut
    /// A typed failure (signature rejected, key mismatch, upload confirmation failed, an in-room event not
    /// sent: `notSent(TerminalReason)`, CR-W7-9; the DM a request needed not
    /// created: `chatNotCreated(TerminalReason)`, CR-W7-10).
    case failed(VerificationFailure)
}

/// Who cancelled: this device with its cause, or the peer (CR-W7-23).
package enum CancelParty: Sendable, Equatable {
    case local(LocalCancelCause)
    case peer
}

/// Why this device cancelled; the wire code stays the spec's, the cause is what the user is told (DESIGN 3.14.10).
/// A row written before causes existed reads as `.user`.
package enum LocalCancelCause: Sendable, Equatable, CaseIterable {
    case user, codesDiffer, scannedCodeIncorrect, reciprocateSecretMismatch, sasMacMismatch, commitmentMismatch,
        repeatedAttempt, protocolViolation
}

/// The pure transition function; effects are executed by intents after the new phase commits.
package enum VerificationMachine {
    /// Returns the next phase and the effects for one input in one phase.
    static func transition(_ phase: VerificationPhase, _ input: VerificationInput,
                           context: VerificationContext) -> VerificationTransition
}
```

Transition rules (verification report mode 4, spec S9):

| Situation | Rule |
|-----------|------|
| Duplicate event (same type and content for the flow) | ignored |
| A second `key`, or a `mac` after the one kept, while the codes are compared or after the user confirmed them (`sasComparing`, `sasConfirmed`) | ignored: the codes shown are the first key's and the first MAC is the one checked, so a comparison in progress never ends `m.unexpected_message` over a message of its own steps |
| `ready` arriving before our own request row (fan-out race) | buffered in `requested` |
| Both sides send `start` with the same method | the start from the lexicographically larger user ID, then device ID, is ignored |
| Both send `start` with different methods | cancel `m.unexpected_message` |
| Event for an unknown flow ID | cancel `m.unknown_transaction`, except `start` (legacy request-less start, accepted from nio, N1) and `cancel` |
| In-room event of a flow this device does not know (CR-W7-24) | opens nothing and sends nothing (spec: users not named in a request's `to`, other than its sender, ignore the events relating to it; another own device's request is not this device's), unless this device's own request to the event's sender in that room is queued or in flight with its event ID not recorded (`VerificationRoomTransport.ownRequest`, DC's send rows): then a placeholder (`origin: .awaitingOwnRequest`) holds the event until `recordInRoomRequest` adopts it. A placeholder is never read by `flows` or `requestedFlows`, its cancel and its deadline send nothing, and an expired one is deleted |
| A request, legacy start or in-room request from a device that already has an open attempt with this device, its keys not yet verified (CR-W7-24) | every such attempt and the new one end `cancelled(by: .local(.repeatedAttempt), code: .unexpectedMessage)`, each sending `m.unexpected_message` to that device (to-device) or relating to its request (in-room): the spec ("cancel all attempts with that device") names no code. Requests from other devices of the same user, and one after the earlier flow ended, are not repeats |
| Request older than 10 minutes or more than 5 minutes ahead (server time) | ignored |
| A received request the user has not answered (CR-W7-25) | its prompt deadline: the earlier of its `timestamp` (`origin_server_ts` in a room) plus 10 minutes and its receipt plus 2 minutes; a legacy start, which has no timestamp, its receipt plus 2 minutes; then `done(.timedOut)` with nothing sent. Accepting moves the flow to the deadlines below |
| Flow without progress for 10 minutes, or 10 minutes after it began (CR-W7-25) | `done(.timedOut)` and `m.timeout`. Every progress before `confirmingSignatures` sets the deadline to the earlier of the progress plus 10 minutes and `startedAt` plus 10 minutes (`startedAt`: the request's receipt for a responder, the recording of this device's request for an initiator, sealed with the phase); `confirmingSignatures` and `awaitingSecrets` keep the idle rule alone |
| A request offering no method Fabric runs (`RequestInfo.sharesAMethod` false, CR-W7-23) | nothing is sent and Accept is ignored (spec: tell the user no supported method was found and let them reject it by hand); the user's decline sends `m.user` |
| The ready this device answers with (CR-W7-23) | `RequestInfo.readyMethods`: `m.sas.v1` when the requester offers it; `m.qr_code.show.v1` when it offers `m.qr_code.scan.v1`, and `m.qr_code.scan.v1` when it offers `m.qr_code.show.v1`, each with `m.reciprocate.v1` on both sides; `m.reciprocate.v1` when either QR method is in. Showing answers scanning, never the same name |
| A mismatch this device finds (CR-W7-23) | the spec code goes out and the result names the cause: `scannedCodeIncorrect` (a scanned code that does not decode, names another flow or carries keys other than the stored ones, `m.key_mismatch`), `reciprocateSecretMismatch` (an attack was attempted, `m.key_mismatch`), `sasMacMismatch` (`m.key_mismatch`), `commitmentMismatch` (`m.mismatched_commitment`), `protocolViolation` (an unexpected, invalid or unusable message); the user's own Cancel is `user` and They Don't Match `codesDiffer` |
| One of our in-room events failed for good in DC's send pipeline (`sendFailed`, CR-W7-9) | before the keys are verified `done(.failed(.notSent(reason)))`, nothing sent; afterwards ignored |
| One own device accepts a fan-out request | the others get `cancel` `m.accepted` |
| User declines | `cancel` `m.user` to every device asked |
| The peer device's keys are not stored, while a `/keys/query` of its user's list is due (`neverQueried` or `dirty`; the request or request-less start itself marks the list dirty, and so does a `ready` from a device the store does not list, so a known contact's new device makes his answered list due again), when this device would fix them: the user accepts a legacy request-less start, a start arrives in `ready`, the peer starts while the user's start is held, the user starts SAS or scans the peer's code in `ready`, or the peer's `m.reciprocate.v1` for the code this device shows arrives (CR-W7-28) | the step is held, nothing sent: the accept (`sasNegotiating(.acceptHeld)`), the start (`sasNegotiating(.startHeld)`), the scan (`qrHeld(.scan)`, once the code read as one of this flow) or the reciprocate (`qrHeld(.reciprocate)`, once its secret matched), until `e2ee.queryKeys` records an answer for that user, in whose transaction the service is told (`DeviceListAnswers`). An answer listing the device sends the `accept` or `start`, checks the scanned code (on a match the reciprocating `start` and `done` go out) or asks the user to confirm the peer's scan (`qrExchanging`); an answer without the device, or one whose `failures` name the user's server (the list is then `failing`, which no query retries until the server reports a change), fails the flow as for an unknown device (`done(.failed(.peerDeviceUnknown))`, `m.key_mismatch`); an answer overtaken by a newer change keeps it held. After the list was answered the steps go on or fail at once. A peer start while the user's SAS start is held is accepted (ours was never sent); any other peer message while a QR step is held is unexpected, as in `qrExchanging`. A simultaneous start finds the keys our start fixed. The sheet shows a held scan as finishing and a held reciprocate as preparing, and asks about the peer's scan only once it is released |
| A `ready` from a device the store does not list (CR-W7-28) | the peer's list is marked due (`refreshDeviceLists`), as a received request marks it: an in-room request reaches every device of the peer, so a device added since the last answer can take it. The user's SAS start or scan and the peer's start or reciprocate then wait for the answer as above instead of failing the flow as for an unknown device |
| The QR code a ready flow shows (CR-W7-28) | built only from stored keys: mode 0x00 from the trusted own master key and the peer's, mode 0x01 (this device trusts the master key) from it and the peer device's key as listed, mode 0x02 (it does not) from this device's key and the master key as published. A device that trusts the master key never shows mode 0x02, which would tell the peer it does not. While a key is missing the ready shows no code; each answer of a query of the peer's list (`deviceListAnswered`) builds the code once the key is stored, sending nothing and keeping the deadline, so no code is ever built from the keys stored before a due query |
| Key requests and other to-device traffic | cannot affect a flow (only events carrying its ID do) |
| Starting SAS | requires user action on both sides; Fabric never auto-accepts or auto-starts |
| A guest account | verifies other people's devices by SAS: every message of a flow goes through `PUT /sendToDevice` or, in a room, `PUT /send`, and the keys through `/keys/query`, all on the module's list (S12). A guest has no cross-signing identity, so its `request` and `ready` offer `m.sas.v1` only (every QR mode carries the shower's own master key) and it MACs its device key alone, as nio does. It accepts requests by either transport and may start one with anyone whose devices it can query (`/keys/query` is listed): in a direct chat with the person that it has joined, the transport the spec prefers between users, and otherwise by to-device messages (the spec allows either transport; "should" use a direct chat), a `request` fanned out to the person's devices (the others get `cancel` `m.accepted` once one answers) or, for a device without request support (nio, N1), the request-less start. It never creates a direct chat (`createRoom` is not listed) and never posts a request in a group room it shares with the person, where every member's client would show it as a message. Its own-device flows do not arise, since a guest has one device. After the MACs pass it uploads nothing (step 1 below signs only with keys it holds): the peer's device, and the peer's master key when it was MACed, become `verified` on this Mac, the master key as a `verified` pin that carries no signature of ours (1.23), and the flow ends `done(.verified)` without `confirmingSignatures`. After an upgrade, once the account holds its first user-signing key, those pins are signed and read back (1.36 step 6) |

Security properties (C70):

- The keys verified are fixed at the start: the peer device's Ed25519 key
  and, when the peer publishes one, its master key, as stored from
  `/keys/query`, never as claimed in messages. The MAC of `KEY_IDS` is
  checked first; the `m.key.verification.mac` key list must contain the
  device key and only keys from the fixed set, with values equal to the
  stored ones; any other key ID or value cancels with `m.key_mismatch`. The
  master key is marked verified only if it was MACed (nio, which has no
  cross-signing, MACs its device key alone).
- MAC method: `hkdf-hmac-sha256.v2` when both offer it (the spec forbids the
  legacy method then); the legacy `hkdf-hmac-sha256` only when the peer
  offers nothing else (nio, N1). Key agreement `curve25519-hkdf-sha256`
  preferred, `curve25519` accepted.
- A device that is not itself verified, or does not hold the self-signing
  key, does not answer own-device verification requests as a verifier
  (element-web#25720, element-meta#2642).
- Own-device verification uses to-device messages only; verification with
  another user uses the DM, created through DC and confirmed in room state
  before the request is sent (element-web#23819), except for a guest, which
  cannot create rooms and uses to-device messages when it has joined no DM
  with the person (table above); in-room verification
  messages use the dedicated session of 1.18. DC implements the transport
  (`VerificationRoomSends`, D14): every in-room verification event is a
  `sync.sendRoomEvent` on the room's verification lane
  (`.serial(.verification(room))`), so it never waits behind a message parked
  on the sharing policy, and the request's recording calls
  `recordInRoomRequest`; DC's batch hands every placed in-room verification
  event to `receiveInRoom` (CR-W7-9). The request goes into a DM the user has
  joined (a DM they are only invited to would hold the send at its own-join
  prerequisite forever), otherwise into a new one. A verification send that
  fails for good (the user left or was banned, the server refused it) is
  handed back to EI in the failing transaction and leaves the lane, which a
  failed head would otherwise block with nothing the user could retry: a flow
  event's failure is the input `sendFailed(reason)`, which ends an open flow
  `done(.failed(.notSent(reason)))` without sending a cancellation the same
  chat could not carry (a flow whose keys are already verified keeps its
  phase), and the flow's later events still queued are discarded; a request's
  failure is recorded by `recordUnsentInRoomRequest` as a flow already
  `done(.failed(.notSent(reason)))` with its peer, so the user sees why nothing
  happened (CR-W7-9). When the DM the request needed cannot be created
  (`sync.openDM` fails for good: the server refuses the invite, the user does
  not exist), DC hands that failure over the same way (`chat: .notCreated`)
  and the flow is recorded `done(.failed(.chatNotCreated(reason)))`, stored
  like a refused start (`.toDevice`, no room to name, nothing sent), so the
  user never waits for a flow that cannot appear (E7, CR-W7-10).

After the MACs (or the QR check) pass:

1. Signatures: verifying another user signs their master key with our
   user-signing key; verifying an own device signs its device key with our
   self-signing key (when held). `e2ee.uploadSignatures` (profile
   `mustSucceed`, lane `.serial(.signatureUploads)`, never behind a parked UIA
   prompt, verification `readBack` through `/keys/query`); tuwunel
   verifies these signatures with canonical JSON (L1 oracle). Pins become
   `verified`. A device that does not hold the user-signing key (a guest, or
   a member device before it holds the key) marks the pin `verified` without
   a signature, and `heldVerificationsSigned` signs it once the device holds
   the key (1.12).
2. Self-verification of this new device requests the three cross-signing
   keys from the verifier. Each `secret_request` is upserted by secret name.
   Replies must answer a live request over Olm and derive the published
   public key for their role. The Mac stores the key in `private_key` and
   signs itself with the self-signing key. The signature is read back.
   Backup key acquisition runs independently (1.27).
3. `done(.verified)` only when steps 1 and 2 are confirmed; otherwise
   `done(.verifiedWithoutSecrets(missing:))` after the timeout.

Requests while the app is closed (attack R1-B10): when the agent owns, an
incoming request (to-device from an own device, or in-room addressed to the
user) creates the flow row in phase `requested` with role responder and marks
`trust` at `.user(own)` in the same transaction; PN's ledger presents a
`verificationRequest` notification from it (PN 1.7.3) whose Verify action
opens the app, which acquires and answers the flow (the flow and its ephemeral
state are persisted, so the handover changes nothing). The notification is
withdrawn when the flow leaves `requested` or expires. The agent never accepts
or starts SAS on its own.

Requested flows reader and expiry (round 2: R2-NOTIFICATIONS-13, CR-W7-23,
CR-W7-25). EI provides PN with a reader of open requested flows, newest
received first (the one a single prompt offers): requester device or user,
flow ID, the request's `methods` and whether Fabric supports one of them
(`RequestSupport`, from `RequestInfo.sharesAMethod`, PN 1.7.10), request
timestamp, receipt (`receivedAt`) and `expiresAt`. `expiresAt` is the prompt
deadline, a `ServerInstant` on the homeserver clock: the earlier of the
request's timestamp (S9) plus 10 minutes and its receipt plus 2 minutes (spec
"Key verification framework": the prompt is dismissed "10 minutes after the
`timestamp` ... or 2 minutes after Bob's client receives the message,
whichever comes first"), where the receipt instant is the `Date` header of the
response that delivered it (backbone 3.7). The prompt also goes at once on the
requester's cancel and on another own device's answer (`m.accepted`, or in a
room that device's ready), both of which end the flow. EI
commits `done(.timedOut)` when `expiresAt` passes, through a deadline scoped to
the owner's lease and evaluated on the homeserver clock: a new owner (after a
handover) compares `expiresAt` with the `Date` header of its first response
and commits the timeout at once if it has passed, so a flow can never outlive
its deadline because the process that armed the timer is gone. Right before
each park the timer reports what it waits for (`DeadlinePark`: the homeserver's
time, any flow change, or a deadline) to an optional observer
(`DeadlineObservation`, CR-W13-78); the account runtime observes nothing, and the
deadline tests read the park after settling the manual clock. PN withdraws
its `verificationRequest` alert at the same `expiresAt` independently of EI's
commit (PN 1.7.3), so the alert never waits for the flow row. An in-room
request addressed to the user is represented by the alert only: PN records its
event candidate as `suppressed(.representedByAlert)`, so one request is one
notification.

Answering secret requests: an `m.secret.request` from an own device this Mac
trusts (`OwnTrustedDevices`, 1.23) is answered with an Olm-encrypted
`m.secret.send` by the owner (app or agent); any other requester is refused
and logged (C70). The answer is checked again before every attempt of its
`PUT /sendToDevice`, from a fresh snapshot of the store and not from the
decision that queued it: the send step carries only the recipients still
trusted, under the same transaction ID, and keeps the engine's growing pause
between attempts. A device that lost that trust meanwhile (an identity reset
here or elsewhere, a master key the server changed, the device signed out)
gets nothing, and so does a forwarded room key
(`OwnTrustedDevices.ownTrustedOnly`). A request is decided only once the own
device list is fresh and no verification flow of this device with the
requester is open: a new device asks for the secrets as soon as its MACs pass,
while the verifying device is still uploading its signature of the new device
and has not read it back, and deciding then would refuse the device it is
verifying (CR-W12-30).

### 1.25 Secret storage and recovery

Secret storage objects are global account data (`m.secret_storage.default_key`,
`m.secret_storage.key.<id>`, `m.cross_signing.master`, `.self_signing`,
`.user_signing`, `m.megolm_backup.v1`) held in DC's account-data tables;
EI reads them through a reader snapshot and writes them through DC's
shared-document lane (read the latest copy, write, read back; Law 16, C22),
one document per type, and only with the typed secret-storage patches of DC
13.3: `describeKey(id)` (create-only), `clearKey(id)`, `addEncryption(keyId)`
and `removeEncryption(keyIds)` (each touches only the named entries of a
secret's `encrypted` map and keeps every other key ID and unknown field
verbatim), `switchDefault(to:)` and the compare-and-set
`switchDefault(expected:to:)`. No EI write replaces a whole secret document,
so a concurrent writer's ciphertext under another key ID is never destroyed
(attack R2-NOTIFICATIONS-07). Every patch has a typed inverse
(`addEncryption` ↔ `removeEncryption`, `describeKey` ↔ `clearKey`,
`switchDefault(expected: a, to: b)` ↔ `switchDefault(expected: b, to: a)`),
which is what an identity operation's compensation runs (1.28).

```swift
/// The result of checking a recovery key or passphrase (backup report mode 8).
package enum RecoveryValidation: Sendable, Equatable {
    /// Secret-storage account data is not loaded yet; the UI waits instead of rejecting.
    case notLoaded
    /// The input unlocks the default key.
    case valid(SecretStorageKeyId)
    /// The input unlocks a key, but the secrets are encrypted with another key.
    case validButSecretsUseOtherKey(SecretStorageKeyId)
    /// The input decodes but unlocks no key description.
    case wrongKey
    /// The recovery key text is malformed (bad character, prefix, parity or length).
    case malformed(RecoveryKeyFormatError)
}
```

- A recovery key is decoded by `RecoveryKeyCodec` (whitespace and line breaks
  ignored). A passphrase derives the key with PBKDF2-HMAC-SHA-512 using the
  description's salt and iterations (accepted up to 10,000,000 so a hostile
  description cannot stall the app; 500,000 iterations cost 153 ms here, B1)
  and runs off the main thread.
- Validation checks the description's `iv`/`mac` when present (either Base64
  form); without them the key is valid when it decrypts a secret encrypted
  under that key ID, and valid by the spec's rule when no such secret exists.
- The validated key is kept only in the running identity operation's sealed
  `material` and discarded when the operation ends, with one exception: an
  operation that made a random recovery key and showed it once
  (`setupRecovery(.random)`, `changeRecoveryKey(.newKey(.random))`,
  `resetIdentity`) and succeeded keeps that key alone, as
  `.secretStorageKey`, in its ended row until the person confirms they saved
  it (`IdentityOperations.confirmKeptRecoveryKey`), so a page left early, a
  quit or the pane's deadline never leaves recovery set up with a key nobody
  saw. `keptRecoveryKey` offers it only while it opens the current default
  key; any later key-changing operation that succeeds forgets it. The table
  and the codec are unchanged: an older build reads such a row as ended and
  never opens its material.

### 1.26 Account crypto configuration verdict

The account's configuration (default key, key descriptions, which key IDs
encrypt each secret, published cross-signing keys, locally held private keys
and their public halves, backup version, backup trust, `m.key_backup`) is
one value, `AccountCryptoConfiguration`, read from one snapshot, and judged
by one pure function (C71). The UI's "key storage" state and every repair
action come from this verdict; after a repair the same function runs again.

| Verdict | Meaning | The one repair |
|---------|---------|----------------|
| `loading` | own keys or secret-storage data not loaded | wait |
| `consistent` | default key decrypts every held secret; every secret is encrypted under the default key only; published keys equal held private keys; backup trusted and its key held when backup is enabled | none |
| `noSecretStorage` | no default key | `setupRecovery` (1.28) |
| `secretEncryptedWithNonDefaultKey(secret, key)` | a secret is not encrypted under the default key | `changeRecoveryKey` re-encrypting every held secret under the default key (needs the user's key); for a secret this device does not hold, entering the key it is encrypted under first obtains it: `adoptIdentity` for a cross-signing secret, `adoptBackupKey` for `m.megolm_backup.v1`, which reads only that secret and keeps the key when it opens the current version (after a reset whose device did not hold the backup key, or a recovery-key change on a device whose held key opened no current version, the old recovery key's cross-signing copies are gone, so only this adoption can succeed, 1.28 step 12). For `m.megolm_backup.v1`, `resetBackup` with the counted consent is the way out for a user who lost that key; with no backup version at all, the re-encryption alone removes the copy, which opens nothing (adopting it needs a version) |
| `crossSigningMissingFromSecretStorage` | default key exists, cross-signing secrets absent | write the held private keys under the default key (needs the user's key) |
| `backupKeyMissingFromSecretStorage` | backup enabled, `m.megolm_backup.v1` absent | write the held backup key under the default key |
| `backupKeyMismatchesBackupVersion` | held backup key does not derive the version's public key | adopt the key from secret storage, or `resetBackup` with consent (1.27) |
| `backupKeyNotHeld` | backup enabled and trusted, no backup key held (a copy in `m.megolm_backup.v1` that opens no current version is never adopted, so this device can neither restore nor back up) | adopt the key from secret storage, or `resetBackup` with consent (1.27) |
| `publicKeysNotPublished` | held private keys are not the published ones because publication never completed | resume the identity operation that generated them |
| `privateKeysMismatchPublished(usages)` | held private keys differ from published ones (reset elsewhere) | drop the stale private keys (they are useless) and re-verify this device (the verification's secret sharing replaces them; no action drops them on its own) |
| `secretAlsoEncryptedUnderOtherKeys(secret, keyIds)` | a secret's `encrypted` map holds entries under key IDs other than the default (left by an interrupted reset elsewhere, a compensated concurrent reset, or another client's multi-key setup); anyone holding such a key can read those copies | "Remove the other copies": `removeEncryption(keyIds)` after the user confirms (no key needed) |
| `backupUntrusted` | the server's backup is neither signed by a trusted key nor matched by a held key | enter the recovery key (key match) or `resetBackup` with consent |
| `backupDisabledByPreference` | `m.key_backup.enabled` is false | none until the user enables it |

The security overview reads this verdict: `SecurityModel` puts it in `SecurityOverview.keyStorage`, read from the same
snapshot as the identity state, and recovery reads as fully set up only for `consistent` and
`backupDisabledByPreference` (`isRecoveryFullySetUp`); a default-key pointer whose key holds none of the secrets is
configured secret storage that needs a repair, never "set up". `SecurityOverview.recovery` keeps saying only whether
secret storage exists (the identity state's input and the pane's set-up or change buttons). Every repair is reachable
as a security action that `SecurityGateway` runs, mapped by one exhaustive switch (FabricUI's `SecurityRepairOffer`):
`setupRecovery` as Set Up Recovery; `storeHeldSecrets` as `SecurityAction.storeHeldSecrets(entry)`, whose entry must
unlock the default key and which runs `changeRecoveryKey(.currentDefault)`; `reencryptUnderDefault` as
`SecurityAction.reencryptUnderDefault(defaultKey:otherKey:obtaining:)`, which first obtains the named secret with the other
key when one is given (`adoptBackupKey` for `m.megolm_backup.v1`, `adoptIdentity` otherwise), the repair sheet asking for
that older key beside the current one; the two backup repairs as entering the recovery key (or the backup key, 1.27) or `resetBackup` with
consent; `removeOtherCopies` as `SecurityAction.removeOtherCopies`, whose consent (`DestructiveSubject.secretStorageCopies`)
names who loses access; `dropStaleKeysAndReverify` as verifying this device. `resumeOperation` has no action yet: its
journal resumes by itself at the next acquisition (CR-W10-15).

Invariants enforced by the writers, not by the verdict: the default key is
never changed before every held secret is re-encrypted under the new key;
secret storage is never written without the cross-signing secrets; a usable
backup is never deleted, and the key in `m.megolm_backup.v1` always opens a
version that holds every key, so its old value leaves secret storage only after
a new version holds everything the old one did (1.27, 1.28). Every writer of the
held secrets (`setupRecovery`, both `changeRecoveryKey`s, `resetIdentity` step 12)
first reads `m.megolm_backup.v1`, then the backup version, and writes the held
backup key only when it derives that version's public key. Every patch of
`m.megolm_backup.v1` it then plans expects the entries that read found (and,
under the target, its own copies): another device that reset the backup and
wrote its key since fails the patch's precondition, and the operation reads and
decides again (`PreconditionPolicy.recheck`, at most five rounds, then
`concurrentEditing`), so that key is never overwritten or removed; a second
decision that no longer carries the key removes the copy the operation wrote
under the target, and the old key's copy stays. Account data has no
compare-and-set on the server, so a write landing between a patch's own read and
its write is still not seen (`BackupKeyRaceTests`, `SecretPatchExpectationTests`;
the audit's S-3). With a version it
does not open, `m.megolm_backup.v1` is left as it is, so a device still holding a
replaced version's key never overwrites, or by `changeRecoveryKey`'s removal of
O's copies removes, the copy that opens the current version (tuwunel test with
two Fabric devices, the checker and both verdicts). With no version, the writer
removes every copy that read found (in the patches that add the held secrets; in
a reset, step 12's patch): none opens a version (another client deleted the
backup and left its key), and one left under O after a recovery-key change, or
under any key other than the default, would read
`secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, O)`, whose adoption by O
needs a version and whose re-encryption has no held key to write. The same
removal lets that re-encryption (`changeRecoveryKey(.currentDefault)`) clear such
a copy left by another client (tuwunel tests: the recovery key changed, and the
re-encryption run, after the backup was deleted with its key left; the checker
and the verdict are consistent and no copy is left). A reset that ended
`consentRequired` answers the pane with the server's count
(`SecurityResult.consentRequired(keysAtRisk:)`), whose status strip offers
Reset Anyway… (`SecurityAction.resetBackupLosingKeys`, its confirmation naming
that count), the reset with `acceptedLoss(keysAtRisk:)`.
The Key backup row offers Reset Key Backup… beside
`secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, _)` as well, for a user who
no longer has the older key.

### 1.27 Key backup

```swift
/// Whether Fabric may upload to the current backup version (backup report mode 6).
package enum BackupTrust: Sendable, Equatable {
    /// Signed by our trusted master key.
    case signedByMaster
    /// Signed by an own device this Mac trusts (`OwnTrustedDevices`, 1.23).
    case signedByVerifiedOwnDevice
    /// Its public key matches a backup private key obtained from a trusted source.
    case keyMatchesTrustedKey(KeySource)
    /// None of the above; signatures from unknown or deleted devices are ignored, not "invalid".
    case untrusted(BackupDistrust)
    /// No version, or not read yet.
    case notApplicable
}
```

| Operation | Mechanism |
|-----------|-----------|
| Reading the version | `e2ee.readBackupVersion` (`GET /room_keys/version`, lane `.independent`, idempotency key `readBackupVersion`, never behind a parked intent) at acquisition (requested in the owner's first fenced transaction, in either role, CR-W8-11), on `M_WRONG_ROOM_KEYS_VERSION`, and when `m.key_backup` changes (`BackupPreferences`, called by the account-data step, CR-W8-14); a differing value from a sync request issued before this process confirmed the user's own toggle is not applied, since it may be the document as it was before that write (`BackupToggleConfirmations`, kept in memory: a relaunch or a change of owner ends every such request; the audit's S-6). A new version changes `backup_state` atomically and bumps `generation` (C73, matrix-js-sdk#4534). A version whose `auth_data` does not decode (no `public_key`, which only an off-spec server sends) is recorded as `unusable` with its version, never as no backup: nothing uploads to it or restores from it, no held copy is dropped, and the configuration verdict reads it as `backupUntrusted`, whose repair offers Reset Key Backup (store version 15, the audit's Y-1). `adoptIdentity` never decides from a store that has not read a version: its unlock check reads `GET /room_keys/version` with the secrets, before the own keys, and records the answer in its decision transaction: when the backup key in secret storage under the entered key derives the version's public key, the key is held, the version is recorded as the one uploads go to (`keyMatchesTrustedKey`) and its restore starts; otherwise the read is recorded with the trust evaluated then (CR-W8-14). |
| Acquiring the backup key from own devices | After the acquisition version read, a verified Mac missing the current backup key asks only its other verified devices for `m.megolm_backup.v1`. Each lease tries one device at a time with at most three requests per device and version and reply windows of 5, 15 and 45 seconds. A newly trusted device becomes eligible, and a new backup generation starts a fresh pass. Replies must arrive over Olm from the currently trusted device addressed by the outstanding request. The request ID is scoped to the version, public key and generation. A fresh server version read must confirm that version and key before adoption, which starts the existing restore. Entering the recovery key remains available while the Mac lacks the backed-up key. |
| What needs upload | `inbound_megolm.backed_up_gen IS NULL OR backed_up_gen < generation` (index `inbound_megolm_by_backup`). A version change is the O(1) `generation + 1`; there is no per-session flag to rewrite (C72, element-web#26892). Every stored session is eligible, whatever path delivered it, including sessions received by the agent (backup report mode 7). |
| Upload | Deferred job `e2ee.backupUpload` (`anyOwner`, profile `maintenance`, triggered by newly stored sessions and version changes, never by a timer): take up to 100 eligible sessions from a reader snapshot, encrypt `session_data` in a `@concurrent` function, `PUT /room_keys/keys?version=v` (with `first_message_index`, `forwarded_count`, `is_verified` true only for direct sessions from devices of verified users), then one chunk transaction for those 100 sessions (a count; its 10 ms is a reported target, 1.33) sets `backed_up_gen = generation` for the sessions whose `row_version` did not change. Logs carry counts only. The job yields to sync and sends (backbone 6.6). |
| Upload rejected with `M_WRONG_ROOM_KEYS_VERSION`, or with `404 M_NOT_FOUND` (the version was deleted: another client's reset, Turn Off Key Storage or Delete Backup) | Re-read the version; uploads pause until trust is evaluated for the new version (stored trust `notApplicable`, which the upload wait of `resetBackup` reads as the version to read again). `M_NOT_FOUND` is never retried as a failure: the version is gone, and nothing else would ask for the read before the next relaunch. Fabric never creates a version in response (C73). |
| Full restore | Deferred job `e2ee.backupRestore` (`appOnly`, profile `maintenance`), started by every path that yields a trusted backup key (recovery key, secret storage unlock, secret sharing after verification, the backup key itself typed where the recovery key goes: `EnteredBackupKey` adopts it with source `userEntry` when it derives the current version's public key, restarts that version's restore, and never writes it to secret storage, CR-W8-15): `restore_progress` rows for every room the store knows, newest activity first (a store that knows no room plans no seed and the job is drained until the first room is stored, since a seed of no room would leave the version unseeded and be planned again on every pass, CR-W13-157); per room `GET /room_keys/keys/{roomId}` (a room the server answers `M_FORBIDDEN` is failed; any other refusal fails the chunk and the room is fetched again after the drain's pause, `BackupRestoreRefusalTests`, the audit's C-7); each session decrypted and validated independently with a per-session outcome (`imported`, `skippedWorseCopy`, `failed(BackupImportFailure)`) and merged through 1.21; counts per reason persisted and shown; a copy whose owner `SessionAttribution` cannot name (its creating device is one the store does not list: never queried, or signed out before this Mac signed in) is held as the server answered it, still encrypted to the backup key (`backup_held_copy`, one row per session and version), and when the first message of its session arrives, in any order relative to the restore and with the server out of reach, `DecryptionService` decrypts the copy with the held backup key, binds it to that message's sender and merges it with provenance `backup(version)`, so a later message of the session from anyone else is refused (`senderMismatch`); a copy that names no signing key is counted and not stored, as nothing could bind it, and one whose signing key is not an Ed25519 key is refused as `invalidClaimedKey`; a held copy opens only with its own version's key and binds only while that version is current, so when the store records another current version, or that none exists, the copies held from every other version are dropped (`HeldBackupCopies.keepOnly`): they are at most one per session of the current version, the server's own backup, about 1.35 KB each on disk (13.5 MB for 10,000 sessions, measured); a store of `e2ee` version 3 or older restores every room again after its upgrade to version 4, from the key it holds, because its restore dropped the copies it could not attribute; a killed restore resumes at the first room not `done` (backup report mode 4); when a room is done, or an on-demand fetch finds no copy of a session, the events still awaiting the backup are classified again a hundred per transaction, and more are left as a follow-up (a `job_mark` of this job naming the room or the session, its priority the last event taken) that the job's next chunk takes before anything else, forward from that event only, so every such event stops saying "Restoring from backup" and none is taken twice while its own fetch is out (`BackupReclassification`, `BackupReclassificationFollowUpTests`; the audit's B-5). |
| On-demand fetch | `e2ee.backupFetch(session)` (`anyOwner`, profile `userVisible`), started once per session and backup version (`backup_fetch_asked`) by the process that records a message undecryptable for a reason the backup can answer (`keyNotYetReceived`, `sentBeforeThisDevice`, `ratchetedPastIndex`) while it holds a key that opens the current version, backup is not turned off and the fetch's kind is registered there; so a key added to the backup after the restore is fetched for its message, and the agent can show a notification's content: `GET /room_keys/keys/{roomId}/{sessionId}`. It preempts the restore job, including when the held copy is ratcheted past the needed index (matrix-rust-sdk#3446). A fetch that found no key is not final: the device that sent the message often backs its key up seconds after it sends, so the first fetch can run before the key is there (the lead's loaded run of 2026-11-15). The owner's retry timer (`BackupFetchRetries`, member owners, both roles, run for the lease) asks again for every session with a `backup_fetch_asked` row for the current version whose messages still wait for a reason the backup can answer, at the pace `BackupFetchPace` sets: 1 minute, then 5 minutes, then 30 minutes after each ask, then not again in that lease; a session already waiting when a lease starts (each launch, and the agent taking the account over) is asked once at the start and then follows the same steps; and every waiting session is asked at once when a version read answers the same version with another `etag` or `count` than the read before it (`backup_keys_mark`, written by `e2ee.readBackupVersion`). No read is added for this: the version is read only for its own reasons (each acquisition, an `m.key_backup` change, `M_WRONG_ROOM_KEYS_VERSION`), and this Mac's own uploads also move the etag, so such a read may ask once more than needed. However many sessions are due, at most 20 are asked in any 60 seconds across the account, the focused room's messages first; later messages of a session never start another fetch. A copy the backup holds but that fails to decrypt or verify leaves its messages showing `backupCopyUnusable`, which the timer never asks again. The timer keeps its pace in memory, so the steps restart with each lease; with 1,000 sessions waiting a launch asks them over 50 minutes. |
| Import strictness | Lenient for `sender_claimed_keys` (optional) and a string-encoded forwarding chain; strict for MAC, padding and key lengths exactly as vodozemac `PkDecryption` decides (element-meta#2338). A failed session is surfaced on its events as `backupCopyUnusable`. |
| Creating a version | Only inside `setupRecovery`, `enableBackup` or `resetBackup` identity operations started by the user, never from login or verification (element-web#26814). The operation reads the current version, posts the new one with `auth_data` signed by the master key and this device, reads the current version again, and if a concurrent device's version won it deletes its own still-empty version and adopts the winner (needs that version's key from secret storage). The winner stores its key in `m.megolm_backup.v1` only after its own read-back, so the loser may read the document before the key is there: a read that finds no copy under the entered default key that derives the winner's public key pauses and reads again (`WinnerKeyWait`: up to 2 s a pause, ended early when sync stores a changed `m.megolm_backup.v1` and never by a commit that leaves it as it was, such as other account data or the same content stored again, 15 reads in all, the count kept in the payload so a restart does not reset it), and only after the last read does the operation end `backupKeyUnavailable`. A version found before the create (another device's create landed first) is adopted the same way: nothing is created, so there is no read-back after a create, and its key is read and awaited as a winner's is. A version that won its read-back can still lose late: a device that read no version before ours existed creates a later one, which becomes current. So the winner reads the current version again before it adopts its own (another version current: it deletes its own and yields to that one as a loser does, writing no key), and once more after its key write, together with `m.megolm_backup.v1`: another version current means it lost late and yields the same way; its own version current but the copy under the default key not opening it (a late loser wrote its key over ours) means the key is stored again, at most five rounds, then `concurrentEditing`. A late loser whose key write lands after the winner's last read leaves secret storage opening no current version; the window is the loser's two requests (fetch, put) between its read before adoption and its write, and the configuration verdict then reports `backupKeyMismatchesBackupVersion` with its repairs. Both devices thus end on the one version. Started without the default key (the security pane holds none after a relaunch), `enableBackup` cannot store the new key; no version existed before its create, so every copy in `m.megolm_backup.v1` opens no version (such as a deleted version's key that a client which deletes backups without clearing secret storage left behind), and the operation removes them all in its key step instead, its read-back removing again any copy written since, in the same rounds. The verdict is then `backupKeyMissingFromSecretStorage`, whose repair writes the held key once the user enters the recovery key; a stale copy left in place would read as `consistent` while a new device that enters the recovery key gets a key that opens nothing. Exactly one version remains (C73 test). |
| Trust by key match | When the held key matches and the master key is held, Fabric adds its master-key signature to `auth_data` (`PUT /room_keys/version/{v}`) so other devices trust the version. The step reads the version's latest `auth_data` immediately before the PUT, adds only its own signature (every other signature kept), reads back, and resumes after any failure by re-reading (`.rebaseFrom` its read step), the same shape as DC 13.2, so a concurrent device's signature is never overwritten. A read-back that misses the signature reads, signs and writes again, at most three writes in all (`OperationRecording.missLimit`, the count carried through each write); after the last miss the operation moves on and trust is re-added later, so a server that drops the signature never holds the account-security lane (CR-W8-14). |
| Replacing a usable backup (`resetBackup`) | Only after the full restore of the old version completed, or with consent that names the server's `count` of keys at risk (C73). The steps keep one rule: the key in `m.megolm_backup.v1` always opens a version that holds every key, so no device's history depends on this Mac's store at any instant (attack R3-NOTIFICATIONS-06). With backup turned off (`m.key_backup` `enabled: false`) the reset ends `backupDisabled` before step (1), with nothing restored, created or deleted: nothing would upload to a new version, so the reset could never finish, and each attempt would leave the server another version. (1) Full restore of the old version V (`e2ee.backupRestore`, which needs the app) or the consent. The restore is made for this reset: `restore_progress` rows of an earlier restore of V, finished or not, are replaced by fresh pending ones, because keys other devices uploaded after that restore are in V and not in the store (C73). When no held key opens V, or the store does not know V as the current version, nothing can be restored and nothing is waited for. A store that knows no room has nothing to restore either: the fresh restore seeds no row, and the wait reads a version without rows as finished while the store knows no room (as the restore job plans no seed then), so a reset on an account with no rooms yet goes on at once. The restore job restores only the version the store knows as current, so the wait also ends once the store stops knowing V as current while V's rooms are still pending (another device replaced or deleted V and a version read recorded that: the read every relaunch makes, or the one after `M_WRONG_ROOM_KEYS_VERSION`); nothing would ever fetch those rooms, and a wait on them would hold the account-security lane, so every later security action, for good. The wait names its end (`RestoreWaitEnd`: `finished`, `versionNotCurrent`, or `interrupted` when its read failed), and the check that follows ends the reset `backupVersionChanged`. Then a check (still before anything is created): count the stored sessions known to be in V (`backed_up_gen` equal to V's generation: uploaded to V, or stored by a restore from V), frozen before the read, then read V's `count`. If V is no longer current, the operation ends `backupVersionChanged`. If the server holds more keys than that count (copies the restore could not store because no sender is known for them or the copy is unusable, rooms the store does not know, keys uploaded after the restore), replacing V would lose them: without consent, and with a consent `acceptedLoss(keysAtRisk:)` that names fewer keys than the server's `count`, the operation ends `consentRequired` and the journal row keeps that `count` (`identity_operation.keys_at_risk`), the number a later consent must name; nothing is created, written or deleted. Freezing the local count before the read means an upload in flight can only add to the keys at risk, never hide one. (2) Create the new version V' with a new key, signed by the master key and this device (the create rules above). (3) Upload every held session to V' (`generation + 1` makes all eligible; `e2ee.backupUpload` drains). The wait for the drain also ends, and so does the reset, once nothing would upload the waiting sessions to V' any more (`UploadWaitDecision`). When V' is no longer current (the store no longer knows it as current because another device replaced or deleted it and a version read recorded that, or the upload job paused with the version to be read again after `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`), the reset ends `backupVersionChanged` with nothing stored or deleted. When V' is still current and nothing uploads to it (another device turned backup off, or a trust that allows no upload), the reset deletes V' (journal step 11, then the version read that records V again) and ends `backupDisabled` or `backupVersionChanged`: V' holds part of the keys and its key is only on this Mac, so a device that signs in would restore from it and miss the rest, and Turn On (`enableBackup`) would find V' and a key in `m.megolm_backup.v1` that never opens it. V is then the current version again, with its key in `m.megolm_backup.v1`, as before the reset. The upload job and the wait decide from one function (`BackupUploadStanding`), and the wait names its end (`UploadWaitEnd`); a paused job changes no row, so a wait on it would hold the account-security lane, and every later security action, for good. (4) Only when nothing remains eligible: re-read the default key, `m.megolm_backup.v1` and the current version (a check step). V' no longer the server's current version or the store's (another device replaced it after the drain, or during it before a version read recorded that) ends the reset `backupVersionChanged` with nothing written: the key step would put a key that opens no current version over that device's key, and step (5) would delete V. Otherwise freeze the key IDs of `m.megolm_backup.v1` other than the default as the stale set, then `addEncryption(default)` with the new key, which overwrites only the default key's entry, plus `removeEncryption(stale set)` in one patch, read back, resuming from the check step after any failure (`.rebaseFrom`). (5) Delete V. Until step 4, secret storage still opens V, which still holds every key it ever held; a device that signs in meanwhile restores from V. Between steps 2 and 4 another device sees the newest version V' without its key in secret storage (`backupKeyMismatchesBackupVersion` for the length of the upload drain); its repairs are "adopt the key from secret storage", which succeeds once step 4 lands, or a `resetBackup` that itself needs consent, so nothing destructive follows from the transient verdict. Without the recovery key: the security pane asks for it before every reset while secret storage has a default key (Reset Key Backup…'s sheet), so step 4 stores the new key under the default. A user who goes on without it, like a pane that holds no key (as after a relaunch), starts the reset with no default key: step 4 cannot store the new key, so its check freezes every key ID in `m.megolm_backup.v1` as the stale set and the key step removes them all, V's copy included, since none opens V', whose key only this Mac holds; step 5 deletes V as usual, every key V held being in V'. The configuration verdict then reads `backupKeyMissingFromSecretStorage`, whose repair writes the held key once the user enters the recovery key, so the pane keeps asking for the key until then, and the reset's consent says that only this Mac can open the new backup until it is entered. A copy of V's key left in place would read as `consistent` while a new device that enters the recovery key gets a key that opens no current version, so everything backed up after the reset would be readable only on this Mac. This is the one path on which the rule above cannot hold, and secret storage then holds no backup key rather than one that opens nothing (tuwunel test with the checker and Fabric's verdict, for the reset with the key and without it). |
| Identity reset | `resetIdentity` does not replace the backup: it carries the existing version forward under the new secret-storage key and signs it with the new master key (1.28 step 12). Nothing is restored, uploaded or deleted, so the reset needs no consent about keys at risk and no step waits for the app. Replacing the backup key as well is the separate `resetBackup` above, offered on the reset's completion sheet. |
| `m.key_backup` | Written `{enabled: true}` by `enableBackup` (step 10) and `{enabled: false}` by `disableBackup` whenever the user toggles backup (S8). `disableBackup` writes only the flag: no backup version is created, changed or deleted and `m.megolm_backup.v1` is untouched (C73); turning backup on again is `enableBackup`, which adopts the version it finds. The flag a user's operation confirmed on the server (its read-back) is `backup_state.preference` in that step's transaction, so uploads stop or resume at once, not only at the echo. From sync, the account-data step hands the batch's last `m.key_backup` to `CryptoIngest.applyAccountData` in the batch transaction that stores it (member owners only; a guest has no backup, PN 1.3.7): a boolean `enabled` that differs from the stored preference is recorded and asks for the version read; content whose `enabled` is missing or not a boolean MUST be ignored (spec), so the preference becomes `unset`, as the configuration verdict reads the same document. At login, `enabled: true` with an obtainable key enables backup in the bootstrap checklist, `enabled: false` keeps it off until the user acts (1.12, CR-W8-14). |

### 1.28 Identity operations journal

Bootstrap, reset, recovery-key change and backup changes are long sequences
across the network. Each is an intent kind in lane `.serial(.accountSecurity)`
whose generated material is committed sealed before the first request, whose
steps are idempotent, and which resumes after any crash (Law 3, C67). An
operation whose journal recorded its end (a precondition that did not hold,
`concurrentEditing`, `consentRequired`) is finished: its journal row shows the
end until the user dismisses it, and its failing intent is handed to its owner
(`IntentKind.failing` returns `.handledByOwner`, CR-W7-9) so it never blocks the
lane as a failed head (C54) in front of the user's next operation, such as
`resetBackup` with the consent a `consentRequired` end asked for. A failure
before the journal ended stays with the user, whose retry resumes the journal.

```swift
/// The journaled identity operations.
package enum IdentityOperationKind: Sendable, Equatable {
    /// No identity exists: create cross-signing keys silently.
    case bootstrapCrossSigning
    /// Create a secret-storage key (random or passphrase) and store the held secrets.
    case setupRecovery(RecoverySetup)
    /// Replace the default secret-storage key, re-encrypting every held secret first.
    case changeRecoveryKey
    /// A new device adopts the existing identity after a valid recovery key or secret transfer.
    case adoptIdentity
    /// Adopt only the backup key in `m.megolm_backup.v1` under the entered key, when it opens the current version.
    case adoptBackupKey
    /// Create a backup version (user action).
    case enableBackup
    /// Turn key backup off (user action): only `m.key_backup` becomes `{enabled: false}`.
    case disableBackup
    /// Replace the backup version (user action, consent rules of 1.27).
    case resetBackup
    /// Replace the whole identity (user action, UIA).
    case resetIdentity
}
```

`adoptBackupKey` (persisted code 10) is the repair that obtains the backup key from an older recovery key (1.26
`secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, O)`): step 1 a check that reads only `m.megolm_backup.v1` and the
backup version and keeps the copy under the entered key when it derives the version's public key (held with source
`secretStorage`, the version adopted and its restore started), otherwise ends `secretsDoNotMatchIdentity` with nothing
stored; step 2 the master key's signature on the version when this device holds the published identity; step 3 finish.
It reads no cross-signing secret: the older key opens none of the current identity's.

`disableBackup` (persisted code 9, after `removeOtherCopies` 8) is one patch phase and the end: step 1
`m.key_backup`: `{enabled: false}` (the `disableBackupPreference` patch group, resuming by fetching the document again,
no precondition that can fail), step 2 finish. It reads, creates, signs and deletes no backup version and never touches
`m.megolm_backup.v1` (1.27, C73). `adoptIdentity`'s unlock check reads the backup version with the secrets (1.27
"Reading the version"), so step 3's signature names the version that check adopted (CR-W8-14).

`resetIdentity` steps. Nothing is destroyed before its replacement is
generated, stored locally, published and confirmed by read-back; the new keys
are written to secret storage only under the new key N and only with additive
patches; the published master is re-read immediately before each group of
secret-storage writes and after the default switch, and every write step
resumes by going back to that check (`resumption = .rebaseFrom(check)`, backbone
4.3), so a precondition can never be skipped by a retry, restart or handover
(attacks R1-B7, R2-NOTIFICATIONS-07, R2-NOTIFICATIONS-08, R2-INTEGRITY-10). The
backup is carried forward rather than replaced, so no key of any backup is
ever held only by this Mac's store and the reset has no long step (attack
R3-NOTIFICATIONS-06):

| # | Step | Placement | Destroys | Retry and crash rule |
|---|------|-----------|----------|----------------------|
| 1 | Generate master, self-signing and user-signing keys and a new secret-storage key N with its key ID (chosen with N, as `setupRecovery` and `changeRecoveryKey` to a new key choose theirs, so the security pane holds N as the default key once the operation succeeded, before sync brings it back) (no backup key: the backup is carried forward, step 12); record the current default key ID O (or none) as seen; seal into `identity_operation.material` | local | nothing | rerun only if step 2 never started |
| 2 | `POST /keys/device_signing/upload` with the new public keys | remote, parks `interactiveAuthRequired` (UIA or `m.oauth` with `org.matrix.cross_signing_reset`) | replaces published keys | identical bytes on retry; identical re-upload needs no UIA (T4) |
| 3 | `/keys/query`: published master equals generated | readBack | | the upload was answered 200, so a read showing the earlier master or none has not caught up: read again after 1, 2, 4, 8, 16 then 30 s, 8 reads in all (`PublicationReads`); another valid master on two reads in a row: `resetSuperseded` (one read of another master can come from a worker that still holds an upload ours replaced, so it is read again); reads exhausted: the generated private keys are stored as this Mac's and the operation ends `publicationUnconfirmed` (journal code 1015, `e2ee` version 9). No read drops the generated keys (B-6) |
| 4 | Sign this device with the new self-signing key, `POST /keys/signatures/upload`, read back | remote, readBack | | idempotent; planned only once this device's keys are published: until then the step (and a refusal) waits while an upload of them is live, and ends `deviceSignatureNotVisible` once none is left (1.12) |
| 5 | Check: the published master (`/keys/query`) still equals the generated one | readBack | | the master from before the operation, or none: a read that has not caught up with step 3's confirmation, read again as at step 3, and once the reads run out the step goes on as step 3 found; another valid master on two reads in a row: compensation, then terminal `concurrentReset` (steps 6 and 7 resume from this check, so a write of theirs whose response was lost may have landed; with nothing planned yet it ends at once) |
| 6 | `m.secret_storage.key.N`: `describeKey(N)` | remote, shared-document lane | nothing (new ID) | `.rebaseFrom(5)`; a latest copy that already holds the description succeeds without a PUT |
| 7 | Each cross-signing secret: `addEncryption(N)` with the new private key; nothing is written under O or any other key ID, and every existing entry is kept | remote, shared-document lane | nothing | `.rebaseFrom(5)` |
| 8 | Check: the published master still equals the generated one | readBack | | as step 5: a lagging read is read again; another master on two reads in a row: compensation, then terminal `concurrentReset` |
| 9 | `m.secret_storage.default_key`: `switchDefault(to: N)` | remote, shared-document lane | the old default pointer | `.rebaseFrom(8)`: a lost response is never resent without the check, so a reset completed elsewhere meanwhile is found (attack R2-INTEGRITY-10) |
| 10 | Check: the published master still equals the generated one, and the latest default is N; record, per secret (each cross-signing secret and `m.megolm_backup.v1`), the key IDs other than N present in it as that secret's stale set | readBack | | published master changed on two reads in a row (a lagging read is read again, as at step 5): compensation (which first runs `switchDefault(expected: N, to: O)`, a no-op when the default is no longer N), then terminal `concurrentReset`. Default no longer N with our master still published: back to 8 (another client wrote a stale default; ours is the identity peers see), at most 5 rounds, then terminal `concurrentEditing` with the verdict of 1.26 |
| 11 | Each cross-signing secret: `removeEncryption(its stale set)` (the superseded identity's keys under O and under any other key) | remote, shared-document lane | copies of superseded keys | `.rebaseFrom(fetchLatest)`; the stale sets are frozen in `material`, so an entry another device adds later is never removed |
| 12 | Carry the backup forward (1.27 "Identity reset"). (a) A version exists and the held backup key derives its public key: `m.megolm_backup.v1`: `addEncryption(N)` with that same key and `removeEncryption(its stale set)` in one patch, then add the new master key's signature to the version's `auth_data` (1.27 trust by key match: re-read, add, read back). (b) No version exists: `m.megolm_backup.v1`: `removeEncryption(its stale set)`, since no copy there opens a version (a client that deletes a backup without clearing secret storage leaves one; left under O it would be a backup key that opens nothing, with a repair that cannot succeed); creating a version is `enableBackup`'s, after the user decides, 1.12. (c) A version exists and no held key opens it: `m.megolm_backup.v1` is left as it is, its stale set included, because an entry under O may be the only copy of that version's key | remote, shared-document lane, readBack | in (a), copies of the same backup key under other key IDs; in (b), copies of keys that open no version; never the only copy of any key that opens one | the patch resumes with `.rebaseFrom(fetchLatest)` and its frozen stale set, as step 11 does, so an entry another device adds later is never removed: in (a) the set frozen at step 10; in (b) every key ID step 12's check read in `m.megolm_backup.v1` before its version read found none; the signature step resumes from its own re-read. The version and every key in it stay on the server untouched; in (c) the operation ends with the verdict `secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, O)`, whose repair is entering the old recovery key, which runs `adoptBackupKey` (O's cross-signing copies were removed at step 11 and belonged to the replaced identity, so `adoptIdentity` with O could never succeed) and then the re-encryption under N, or, for a user who lost O (the common case: every device lost, the identity reset on a new Mac), Reset Key Backup… with the counted consent (1.27): the reset ends `consentRequired` naming V's `count`, and Reset Anyway… replaces V accepting that loss (tuwunel tests of (b) and both ways out of (c)) |
| 13 | Drop `material` (a made random recovery key stays until confirmed, 1.25); terminal `succeeded` | local | | |

Compensation (`concurrentReset` found at step 5, 8 or 10). Another device
published its identity after ours, so its secrets, not ours, must remain. The
operation runs the inverses of every secret-storage patch it planned (completed or possibly sent), newest
first, each through the same shared-document algorithm: the default back to O
only if it is still N, `removeEncryption(N)` on every cross-signing secret,
`clearKey(N)`. Because every patch touched only entries this operation added,
the other device's entries (and anything else) are untouched whatever
interleaving occurred. Compensation steps are journal steps
(`compensating(k)`), so a kill resumes them. The terminal state reports the
verdict of 1.26 recomputed: the other device's identity stands, this device's
private keys are `privateKeysMismatchPublished` and the user is offered
verification.

What other clients can see. Between steps 7 and 9 (seconds of network time,
no UIA and no app needed, because steps 3 to 12 run in whichever process owns)
the new keys exist only under N, which is not yet the default: a client
reading the default O meanwhile finds only the superseded identity's keys and
reports a mismatch for those seconds. The new private keys are never encrypted
under O, so a holder of the old recovery key (the reason a user may reset)
never gains the new self-signing key (attack R2-NOTIFICATIONS-08); after step 11
the superseded keys are gone from secret storage as well. The backup key is
the same before and after the reset, now under N instead of O: a holder of O
learns nothing new from secret storage, but anyone who already decrypted the
backup key under O can keep reading the backup with access to the account,
which is why the completion sheet offers "Also replace the key backup"
(`resetBackup`, 1.27, with its own restore-or-consent rule). A third client that
interrupts its own reset is still reported as one verdict with one repair
(1.26), never a spinner (element-web#34642).

Cancellation before step 2 discards the material and leaves the old identity
untouched. After step 2 the operation can only roll forward or compensate (the
published identity has changed). A wrong UIA password re-prompts within step 2
(element-x-android#4280). If the app quits at any step, the next owner (app or
agent) resumes; only step 2 (UIA) waits for the app.

The other operations follow the same two rules: write secret storage only with
the typed patches of 1.25, and resume a write after a precondition step by
returning to that step. `changeRecoveryKey` adds each held secret under the new
key (the backup key only when a version read just before shows that it opens
the current version; when that read finds no version, the same patches remove
every copy in `m.megolm_backup.v1`, 1.26), then `switchDefault(expected: O, to: N)`; a default changed elsewhere
fails the precondition (typed `concurrentRecoveryKeyChange`), and the
compensation removes the entries it added; after the switch it removes the O
entries it recorded. `setupRecovery` uses `switchDefault(expected: none, to:
N)`, so a recovery set up concurrently on another device is detected
(`recoveryCreatedElsewhere`, offering to enter that key) instead of clobbered.
The rollback marker uses `advanceMarker` with its precondition in `merge`
(1.7), and the backup trust signature re-reads `auth_data` before its PUT
(1.27). No other EI kind writes a server document after a check.

### 1.29 Encrypted attachments

`AttachmentCipher` (FabricCrypto) encrypts in streaming fashion: a fresh
256-bit key and a fresh IV whose high 64 bits are random and low 64 bits are
zero per file (an image and its thumbnail never share key and IV), AES-CTR,
SHA-256 over the ciphertext, JWK `A256CTR`, `v2`. ES's `MediaPreparer` calls
it while staging a file for a send (ES 1.5.7): the source streams straight into
a staged ciphertext file, so a plaintext copy of an outgoing attachment is
never written to Fabric's storage, and the `EncryptedFile` object (key, IV,
hash) travels in the command's sealed payload (backbone 4.2) and the intent's
sealed payload. The key is a fresh random value per file, not ratchet state,
so generating it in the producing process breaks no owner-only rule. Whether
the ciphertext is uploaded as an encrypted attachment or decrypted for an
unencrypted room is the same `EncryptionDecision` as the event's (C94, DC
12.5). For
downloads, FabricMedia streams ciphertext through `AttachmentDecryptor`,
which hashes the ciphertext as it goes and writes plaintext to a staging file
that is renamed into place only when `finish()` returns `.hashMatches`; a
mismatch deletes the staging file and reports `mediaTampered`.

### 1.30 History sharing (v1.19)

Send side, when Fabric invites a user (S6): DC's invite intent depends
(`mustAttemptFirst`, so a failed bundle never blocks the invite) on
`e2ee.shareHistory(room, invitee)`. DC's `MembershipHandler` (the import of
`sync.membership`) creates the share in the import transaction of an invite to
a room the store knows is encrypted, unless the room's history visibility is
known to keep history from new members (`HistorySharingRule`); a guest's
pipeline creates none (D7, D15; `DataCoreProfile.inviteHistory`, A53):

1. If history visibility is `invited` or `joined`, no bundle (the spec
   allows not sharing). While the room waits for the state refresh a
   `state_after` that lagged its own timeline asked for (DC 6.10), the
   visibility reads unknown until the refresh lands, so the share hands the
   wait to a copy of itself that depends on that refresh
   (`RoomFactsSource.pendingStateRefresh`) with `mustAttemptFirst` and
   succeeds, as step 5 waits for the device-list loop; the copy decides on the
   refreshed visibility, and waits again if the refresh's attempt left the
   room waiting. A visibility unknown for any other reason means no bundle.
2. When backup is enabled, finish the restore of that room's keys first: the
   `restore` step fetches the room for the stored known version
   (`GET /room_keys/keys/{roomId}`; any refusal other than `M_NOT_FOUND`
   skips the restore) and decrypts off the writer, holding the sessions in
   memory; `merge` steps then merge at most 250 per transaction, and the last
   marks the room restored and reclassifies its events awaiting the backup
   (CR-W8-5).
3. Build a `RoomKeyBundle` of the room's shareable sessions only
   (`shared_history` true, 1.21); other sessions go to `withheld` with
   `m.history_not_shared`.
4. Encrypt and upload it as an attachment (1.29) through DC's upload step.
5. Make sure the invitee's list is up to date (1.14): the upload's record
   follows the invitee and marks the list dirty, which asks the tracker's one
   query loop (`e2ee.queryKeys`) for it. The share never queries or applies a
   list itself, so an older answer of its own cannot overwrite a newer list
   (the spec's /keys/query race; the loop's own answers skip a user only when
   a later answer is already applied, 1.14). Its `query` step (local) goes on once the
   list is `fresh` at the marked generation or later, or `failing`; until then
   it hands the wait to a copy of the share at that stage that depends on the
   loop with `mustAttemptFirst` and succeeds, so each answer of the loop
   releases the copy, which checks again, and the invite is not held up.
6. Olm-send `m.room_key_bundle` only to the stored devices cross-signed by
   their owner; never to others (MUST, S6).

The spec's indication that messages may be shared with future members is one
room fact, `RoomFacts.historySharing` (`HistorySharingDisplay`:
`sharedWithNewMembers`, `notShared`, `unknown`), derived from the room's sticky
encryption and its history visibility by `HistorySharingRule`, the same rule
that sets the `shared_history` flag of the next outbound session (and decides
whether an invite shares history); the S5 rotation keeps the active session's
flag equal to the fact before any send. FabricPresentation's
`RoomHistorySharingModel` follows it live for the details panel (A82).

Receive side: an `m.room_key_bundle` from user U for room R creates
`pending_bundle(R, U)`. When DC reports our membership in R changing from
invite (sent by U) to join within 24 hours of server time after
`received_at` (DC's `InviteJoins`, from the join intent's recording and from
the sync applier, each dated by the server's `Date`; CR-W12-61), or when the
bundle arrives within 24 hours after such a join,
the deferred job `e2ee.importBundle` (`appOnly`) downloads, verifies the
hash, decrypts, and imports only R's sessions with provenance
`historyBundle(inviter: U)`, merged through 1.21; messages decrypted with
them show "keys shared by U". Otherwise the row waits for a later
invite-and-join from U (the spec's DoS rule). The row's `EncryptedFile` holds
the key that opens a file of room keys, so it is sealed for its row like every
stored secret (`CryptoStateCodec`, A4), opened only for the import, and
discarded in the transaction that marks the bundle `imported` or `expired`; a
row an older build wrote clear is sealed by the owner's first transaction
(`PendingBundleStore.sealClearFiles`). The download's ciphertext lives in a
`staging/bundle-*` file only while the download runs, and a file a crash left
is removed when the next download starts. A download failure because the
media expired (404 `M_NOT_FOUND`) marks the row `expired` and the affected events
keep their UTD reason (`sentBeforeJoin`); any other refusal of the download fails
the chunk and leaves the row `importing`, and the drain tries again after its
growing pause (`BundleDownloadRefusalTests`; the audit's C-6).

DC forgets U once the join replaces the invite, so EI records each join DC
reports (`HistoryBundles.joined`) for 24 hours itself: durable work marks of
`e2ee.importBundle` (`BundleJoinWindows`, one per room and inviter, the join's
server time as the mark's priority, a later join replacing an earlier one),
which a bundle arriving later is checked against and which the import job
removes once their 24 hours are over (CR-W8-11).

A bundle names each session's creating device, never its owner, and 1.21
stores a session only with an owner (`SessionAttribution`); a backup's copy
whose owner is not known yet is held instead and bound to the sender of its
session's first message (1.27), a bundle's session is not. Right after a
join the owners' devices are often not stored yet: the room's members, U
among them, are queried only once the join's state is applied. So the import
never marks a bundle `imported` while a session it cannot attribute could
still get an owner. It waits while R's state is not applied (its encryption
unknown), while U's device list is not followed (the job starts following it
and asks for the query) or not queried, and while any followed list waits for
a query (`failing` counts as known, C31). Meanwhile it stores the sessions it
can attribute and keeps the bundle `importing` with its decoded sessions
held in memory (downloaded again by the next owner after a restart), and
the drain, which plans again after every commit, merges them once the wait is
over. The wait ends at the latest 48 hours after the bundle arrived. What is
still unattributed then (devices no followed user owns and no stored event
names) is not stored, and the bundle's other sessions stay stored; unlike the
backup's and an imported file's copies, these sessions are not held for a
first message.

### 1.31 Key export and import

Export (`e2ee.exportKeys`, `appOnly`, user command): reads sessions page by
page from reader snapshots and streams `ExportedSessionData` JSON through
`KeyExportWriter` (AES-CTR and HMAC computed incrementally, Base64 line
wrapping) into a file chosen by the user through the save panel; memory stays
bounded by the page size (matrix-rust-sdk#2914). Import (`e2ee.importKeys`,
`appOnly`): streams the file, verifies the HMAC before trusting any
plaintext, decodes each session independently with a per-session outcome,
and merges through 1.21 with provenance `imported(.exportFile)`; imported
sessions become eligible for backup upload. A batch leaves the import, its
counts join the totals and the last batch reports the import finished only
once the batch's transaction committed (DC 5.5 `committed`, backbone
CR-W8-9), so a transaction that fails, even after the job's commit body
returned, offers the same batch again and a last batch that was never stored
is never reported imported.

A file names each session's creating device, never its owner, so the import
attributes it as the restore does (`SessionAttribution`). A session it cannot
attribute (a device the store does not list) is held in `import_held_copy`,
its ratchet sealed like a stored session's, and bound to the sender of the
first message of its session (`HeldImportCopies`, `DecryptionService`), so a
later message of that session from anyone else is refused (`senderMismatch`).
One row per session: a later import keeps the copy that starts earlier, and a
session stored by any path drops its held copy. Every session of the file is
counted once (`KeyImportCounts`): imported, held until a message needs it,
already on this Mac (stored or held, as good or better), or refused with its
reason: unreadable, another algorithm, a signing key that is not an Ed25519
key, no signing key (nothing could bind it), or contradicting the session
held under the same ID. The pane says the import finished with those counts
(`SecurityCopy.importFinished`). Importing the same file again adds nothing
and replaces nothing: every session is already on this Mac. The held copies
are bounded by the distinct sessions of the files imported.

### 1.32 Observability

| Category | Content (levels per backbone 7.1) |
|----------|-----------------------------------|
| `crypto` | per event at `debug` only: to-device receipt (type, hash-masked sender device, `org.matrix.msgid`/`app.fabric.trace`, outcome case), decryption outcome, UTD reason with session and sender hash. Per batch at `notice`, only when a count is not zero: counts per to-device outcome and per UTD reason (attack R1-P17). Per page at `info`, never `notice`: the decryption counts of a write outside the stream (a `/messages` page, the notification gap fill's included, a `/context` island, a fetch by ID, a `/relations` or thread page), so a backlog paged in behind a `limited` `/sync` adds no persisted line per page (backbone 7.1, CR-W13-137). At `info`/`notice`: Olm session created, repaired; Megolm session created, rotated (reason case), shared (session ID hash, index, recipient count, withheld count); key upload and claim outcomes; gate transitions at `notice`; retirements at `fault`. |
| `verification` | flow transitions with flow ID hash, method and cancel code; signature upload confirmations. |
| `backup` | version reads, trust verdict changes, upload and restore chunk counts, import outcome counts per reason. |
| `identity` | registry stage transitions, custody verdicts, Keychain OSStatus classification, refresh outcomes with generation numbers, login stage failures. |

Signposts: `crypto.toDevice` (per batch), `crypto.megolmBatch` (pre-decrypt
per room), `crypto.olm` (per Olm operation), `backup.chunk`. New interval
names requested in section 7: `crypto.keyShare`, `identity.keychain`.

Unloggable types added by EI, each wrapping `SecretBytes` with an empty
mirror and no printable or `Encodable` conformance (backbone 7.3):
`OlmAccountSecrets`, `OlmSessionState`, `MegolmOutboundState`,
`MegolmInboundState`, `MegolmSessionKey`, `MegolmExportedKey`, `SealingKey`,
`SecretStorageKey`, `CrossSigningPrivateKey`, `BackupPrivateKey`,
`SasSharedSecret`, `DecryptedPayload`. Reveal accessors live only in
FabricCrypto, the sealing codec and `KeychainCalls.swift` (reveal allowlist,
lint L5). Export Logs scans for recovery-key-shaped strings as well: 48 base58
characters beginning with `Es`, with or without spaces every four characters
(verified by encoding 2,000 random keys; backbone 7.6).

### 1.33 Performance budgets

Release build, this machine class; derived from B1. Each row is a product target protected by a counted test in the
normal suites (backbone Law 22, owner decision 18, docs/TESTING.md rule 4): decryptions performed, sessions per
transaction, transactions and rows per batch, bytes held, requests. No row's mechanism is a time: a batch, chunk or
part stops at a count, so its transactions and crash points are the same on any machine. The times are measured by
`FabricBench` (EI folder, 4.5) and the `*ReportTests` suites into the release report, which never fails a run
(CR-W13-26). A row marked *report only* says why no count bounds it further; "none built" means no report measures it
yet.

| Operation | Target (reported) | Protected by (gating count) | Reported by |
|-----------|-------------------|-----------------------------|-------------|
| Megolm decryption of one event (cached ratchet, signature check, AES, HMAC) | p50 50 µs, p99 1.5 ms (uncached worst-case ratchet advance) | *Report only*: the cryptography's constant cost per event; the count is that a stored decryption is never repeated (`DecryptionCountTests/relaunchOverDecryptedEventsMakesZeroMegolmDecryptions`) | `e2ee.megolmDecrypt500Events` |
| Pre-decryption of 500 encrypted events across 50 rooms (8 cores) | 15 ms | *Report only*: parallel cryptography across cores, which no count bounds; the scenario's functional check counts every event decrypted against the snapshot | `e2ee.megolmDecrypt500Events` |
| To-device batch of 100 `m.room_key` (Olm decrypt, upsert, waiting-event lookup) inside the batch transaction | 40 ms | A head segment holds at most 100 to-device events (`ProductionBoundsTests/segmentBoundsAreBackboneTwoPointOnesValues`) and the cursor reads at most one part of them per step (`SegmentCursorReadBoundTests/toDeviceReadsNeverExceedOnePartPerCursorStep`) | none built |
| Encrypt step of one room event (Megolm, seal, commit) | 1 ms excluding the commit's fsync (backbone F4) | *Report only*: one encryption and one seal per event, a constant amount of cryptography | none built |
| Key-share preparation for 1,000 recipient devices with existing Olm sessions | 100 ms | Each room-key request carries at most 20 devices and notices 100 (`ShareDistribution`); *report only* for the preparation's transactions until a count test pins them (CR-W13-126) | none built |
| Re-decryption after late keys: at most 200 waiting events per transaction across all keys it imports | 20 ms for the inline re-decryption | Exactly 200 inline, candidates first, the rest left to `e2ee.redecrypt` in chunks of 100 (`DecryptionCountTests/lateKeysDecryptAtMostTwoHundredWaitingEventsInlineCandidatesFirst`, `SyncEngineKeyDeliveryTests/sixteenEventsUnlockedByOneResponseDecryptEightInlineAndTheRestInChunksOfFour` (the same split through the engine on a lowered budget: 8 of 16 inline, the rest in chunks of 4), `BatchLimitTests/redecryptionDefaultsToOneHundredPerChunkAndInlineDecryptionToTwoHundredEvents`); a transaction importing 400 keys is bounded by its count (4.5) | `e2ee.redecrypt200OnLateKey`, `e2ee.fourHundredForwardedKeysDecryptAtMostTwoHundredInline` |
| Membership tracking of one state part of an oversized room (500 member events of an encrypted room: tracked-user upserts and query intents) | 15 ms, inside the part's 50 ms (DC 17) | Each state part tracks only its own members and every joined member is tracked once (`SyncEngineLargeRoomTests/encryptedJoinLargerThanAStatePartTracksMembersPartByPart`, under a lowered `SegmentBudget`); the part's size is DC 6.4's count | none built |
| Backup: local part of a version change with 400,000 sessions | under 1 ms (one row) | One row written, in steps equal at 1,000 and 40,000 sessions (`BackupVersionChangeWorkTests/versionChangesWriteOneRowInStepsEqualAtOneThousandAndFortyThousandSessions`) | none built |
| Backup upload chunk (100 sessions: encrypt off-writer, record in one transaction) | transaction under 10 ms | 100 sessions a chunk (`BackupUploadLimits.standard`, `BatchLimitTests/backupUploadDefaultsToOneHundredSessionsPerChunk`); ten sessions upload in chunks of exactly two under lowered limits, and after a kill only the chunk left unrecorded is sent again (`BackupUploadIntegrationTests/killAtHalfUploadResumesWithoutReupload`) | none built |
| Restore of 20,000 sessions | under 60 s of wall time excluding network; no main-thread interval over 16 ms | At most 250 session copies merged per transaction (`BatchLimitTests/backupRestoreDefaultsToTwoHundredFiftyCopiesAndAHistoryShareMergesAsMany`, `ShareHistoryRestoreChunkTests/largeRoomRestoreMergesAtMostOneBatchPerTransaction`), and a chunk whose commit fails keeps its sessions for the next (`BackupRestoreChunkTests/chunkWhoseCommitFailsKeepsItsSessionsForTheNextChunk`); the main-thread clause is held by backbone 6.2's structural fences, not a count: the restore is the deferred job `e2ee.backupRestore`, whose chunks run on the job drain's actor (`JobDrain`), FabricE2EE declares nothing main-actor, and the UI cannot import Security or CommonCrypto (backbone G5, lint L1), so a main-actor caller can only `await` it; a main-thread interval is a signpost and report figure that fails no test (backbone 6.2, CR-W13-141) | none built |
| Key import of an export of any size | the text the readers hold and the sessions held before their transaction commits are constant over the file | `e2ee.keyExportReader` and `e2ee.importSessions` peak at the same values for a file eight times larger, at most one piece and one element of text and two transactions' sessions (`KeyImportIntegrationTests`; CR-W13-85); every batch merges in the same steps at ten times the sessions (`KeyTransferWorkTests/importOfANioShapedFileHoldsTheSamePeaksAndMergesEveryBatchInTheSameStepsAtTenTimesTheSessions`); 500 sessions and 256 KiB pieces (`BatchLimitTests/keyImportDefaultsToFiveHundredSessionsAndQuarterMebibytePieces`) | none built |
| Cold start with 5,000 already decrypted events | zero Megolm decryptions before the first frame | `DecryptionCountTests/relaunchOverDecryptedEventsMakesZeroMegolmDecryptions` | `e2ee.coldStartZeroDecryptions` |
| Keychain read on the launch path | off-main; placeholders after 50 ms (backbone 6.2) | The deadline is a clock rule on the custodian's manual Keychain clock, which a deadline test advances by exactly the bound (`KeyCustodianDeadlineTests`, CR-W13-49) | |
| Identity gate | two or three requests (marker read, write, read-back) once per boot session; never on the sync path; zero on handovers and relaunches within a boot | Zero gate requests on a relaunch in the same boot (`IdentityGateIntegrationTests/relaunchDoesNotRotateOrGate`) | |
| Custody mirror | at most one Keychain write per outbound-crypto commit, coalesced and started after the commit, off the writer and off main; a remote step waits for it only while it is still running; zero writes while no outbound crypto happens (the agent idles with none) | The watermark advances once per outbound-crypto transaction (`CustodyWatermarkTests/everyOutboundCryptoWriteAdvancesWatermarkOncePerTransaction`) and concurrent outputs share one mirror write (`CustodyMirrorTests/concurrentOutputsShareOneMirrorWrite`) | |
| Agent idle | no EI timers except verification deadlines while a flow is open and the proactive refresh timer (one sleep until the due instant) | Exact on the manual clock: the refresh decision and loop (`ProactiveRefreshDecisionTests`, `ProactiveRefreshLoopTests`); the agent's whole idle schedule is backbone 9.1's idle-wakeup row | |

### 1.34 What EI registers with the runtime

Intent kinds (backbone 4.7), with profile, lane and verification:

| Kind | Profile | Lane | Remote verification |
|------|---------|------|---------------------|
| `e2ee.uploadKeys` (device, one-time, fallback keys; also the empty confirmation) | mustSucceed | independent; one batch at a time by construction (1.13) | response |
| `e2ee.queryKeys` | mustSucceed | independent | response |
| `e2ee.claimKeys` | mustSucceed | independent | response |
| `e2ee.sendToDevice` (room keys, withheld, forwards, secrets, dummies, requests, verification) | mustSucceed | independent | response (`PUT` with transaction ID) |
| `e2ee.repairChannel` | mustSucceed | independent | response |
| `e2ee.requestKey` | bestEffort | independent | response |
| `e2ee.uploadSignatures` | mustSucceed | `.serial(.signatureUploads)` (automatic) | readBack (`/keys/query`) |
| `e2ee.confirmIdentity` (rollback marker) | mustSucceed | `.serial(.identityGate)` (automatic) | readBack (`advanceMarker` through DC 13.2, `.rebaseFrom(.fetchLatest)`) |
| `e2ee.identityOperation(kind)` | mustSucceed | `.serial(.accountSecurity)` (userInteractive) | readBack per step; secret-storage writes resume from their preceding check step (1.28) |
| `e2ee.readBackupVersion` | mustSucceed | independent | response |
| `e2ee.backupFetch` | userVisible | independent | response |
| `e2ee.shareHistory` | userVisible | independent | response |
| `account.deleteDevices`, `account.changePassword`, `account.deactivate`, `account.logoutAll`, `account.administrativeContact` | userVisible | `.serial(.accountSecurity)` (userInteractive) | response; deletions read back with `GET /devices` |
| `edge.profileEdit`, `edge.profilePhoto` | userVisible | `.serial(.profile)` (userInteractive) | response; the profile's own lane, so a profile edit never waits behind an identity operation that waits for the person or that the server keeps refusing (K11, 2026-11-18) |
| `account.renameDevice` | userVisible | `.serial(.deviceRenames)` (userInteractive) | response; a lane of its own: no authentication and no identity, so never behind an identity operation |
| `edge.adminModeration` | userVisible | `.serial(.administration)` (userInteractive) | response; a lane of its own, for the same reason |

Only `.serial(.accountSecurity)` holds kinds with `userParking == .mayPark`;
every lane that outbound crypto or the gate waits on is `automatic`, and lint
L13 rejects a registration that breaks this (attack R1-IC-02, BB-A26).

A guest's owner registers the same kinds and command handlers (so no creator
meets an unregistered kind and no command row holds its lane), but composes
none of the work that would start the kinds outside the module's list:
1.36 lists what a guest profile leaves out.

Deferred jobs: `e2ee.redecrypt` (anyOwner), `e2ee.backupUpload` (anyOwner),
`e2ee.backupRestore` (appOnly), `e2ee.importBundle` (appOnly),
`e2ee.exportKeys` and `e2ee.importKeys` (appOnly), `e2ee.salvageRetired`
(appOnly, member owners only, 1.11), `e2ee.answerRequests` (anyOwner), `e2ee.answerSecrets` (anyOwner),
`e2ee.verificationDeadlines` (the lease-scoped `VerificationDeadlines` hook, CR-W7-3), `e2ee.backupFetchRetries` (the lease-scoped `BackupFetchRetries` timer of member owners, 1.27 "On-demand fetch"), `e2ee.prune` (anyOwner: one-time
keys beyond retention, `olm_seen` rows older than 100,000 commits, expired
verification flows).

Commands (backbone 10.4, added): `startVerification`, `acceptVerification`,
`confirmSas`, `rejectSas`, `cancelVerification`, `scanQR`, `confirmQRScanned`,
`acknowledgeIdentityChange`, `withdrawVerification`, `setSharingPolicy`
(`e2ee.sharingPolicy`, 1.18),
`setupRecovery`, `enterRecoveryInput`, `changeRecoveryKey`, `resetIdentity`,
`enableBackup`, `disableBackup`, `resetBackup`, `restoreBackup`, `exportKeys`,
`importKeys`, `retryKeyShare`, `retrySecretTransfer`,
`provideInteractiveAuth(intent, authData)`, `refreshCredentials`,
`signOut`, `removeRetiredSessionData`, `deleteDevices`, `renameDevice`,
`changePassword`, `deactivateAccount`, `logoutAll`.

Password change (CR-W11-22). `ChangePasswordOperation` takes a
`StrongPassword`, so its caller (the settings form, not built yet) judges the
typed text with `PasswordStrength` and shows the shortfall before an operation
exists; the guest upgrade's password (1.36) follows the same rule. A server
whose own policy refuses the new password ends the intent with
`.rejected(M_WEAK_PASSWORD)`, which `PasswordChangeFailure(_:)` names
`weakPassword`; every other end keeps the intent's terminal reason.

Account management policy (owner decision 15, CR-W5-12). Every account
operation asks, before each request it sends, what the account's server
allows: `AccountManagementPolicy` (FabricAccount, `AccountManagement/Policy/`)
is a pure value over the stored server facts (ES 1.2.5: `/versions`,
`/capabilities`, `/auth_metadata`) and `ServerAccountPermissions` is the
capability reader of S6 over them (`StoredServerFactsSource`, implemented in
FabricRuntime by `StoredPolicyFacts` over the account's readers); facts the
store never recorded are read from the server once before the request, never
guessed, and a read that fails fails the step as the request would have. The
policy answers each account action as `native`, `unavailable(reason)`,
`accountManagement(URL)` or `unknown`. A server whose `/auth_metadata` is known
uses the OAuth 2.0 API, so account management goes to its page: the password
and the contacts open `org.matrix.profile`, deactivation
`org.matrix.account_deactivate`, another device's sign-out
`org.matrix.device_delete` with `device_id`, sign out everywhere
`org.matrix.devices_list` (an action the server does not list opens the page
itself, parameters percent-encoded); without a usable `account_management_uri`
none of them is offered, never the native one. On a legacy server
`m.change_password` and `m.3pid_changes` decide the password and the contacts
(absent means allowed; `enabled: false` is said to the user). Profile fields
follow `m.profile_fields` when listed (`enabled`, then `allowed`, then
`disallowed`), otherwise `m.set_displayname` and `m.set_avatar_url` for those
two fields (absent means editable) and v1.16 for every other field; removal
needs v1.16. `m.account_moderation` grants lock and suspension separately and
absence grants neither. Each `AccountOperation` states its `permission(under:)`;
`AccountOperationKind`'s `send` step never sends a withheld request and fails
the intent with `TerminalReason.notPermittedByServer`, which the departure counts
as nothing sent. Identity-server binding and device renaming are not decided by
the policy. The window reads the same policy through
`AccountSettings.serverPermissions` to offer only what the server supports,
and `AccountCapabilities` (FabricPresentation, ES 1.4.7) maps it onto the
account actions the views offer. A guest's token cannot read `/capabilities`
(`guest_access.md` does not list it, and ES's facts loop reads none for a
guest), so `StoredPolicyFacts` for a guest answers them as absent
(`AccountManagementPolicy.readByGuest()`): the specification's defaults apply,
the typed guest name is queued at creation and sent, and no request outside
the module's list goes out (CR-W5-18).

Own profile and server administration (CR-W5-18). `edge.profilePhoto`
(FabricAccount `ProfilePhotoKind`, `.serial(.profile)`, so it stays
ordered with `edge.profileEdit` and never waits behind an identity operation) sets the user's photo as one durable intent:
the picture, rendered by FabricMedia's `ProfilePhotoRenderer` to at most 512
px and below the stored `m.upload.size`, is copied into the account's
`staging/profile-photo/` folder (named by the intent ID, outside the staged
message media the DC 12.5 sweep reads) before the intent is written. The
folder is an `AccountFolder` (backbone 3.1): Settings stages outside the owner,
after its awaited policy and upload-limit reads, so when a logout's wipe
retired the account directory meanwhile (1.11) the picture is not written
(`PhotoStagingFailure.notWritten`, the photo fails) and the directory is never
made again (CR-W13-71). `prepare`
asks the policy for `avatar_url` (a withheld change ends
`notPermittedByServer`) and compares the size with the stored `m.upload.size`
(a larger file ends `rejected(M_TOO_LARGE)`, nothing sent), then
`POST /media/v1/create` (`M_UNRECOGNIZED` falls back to a plain upload);
`upload` sends the bytes unencrypted (a profile photo is public), to the
created URI so a resend reuses it; `setAvatar` reaches crash point
`profilePhoto.afterUpload` and writes `avatar_url`; the staged copy is deleted
when the intent ends, and never before: a `setPhoto` run that ends while its
intent stays in the owner (its task cancelled while the intent is queued or in
flight, or a park other than `accountRestricted`) leaves the picture for the
intent's upload. Removing the photo is `edge.profileEdit`'s removal of
`avatar_url`. FabricAppRole's `ProfileSettings` (`AccountSettings.profile`,
for W14.9's Accounts form, no views) reads the own profile with
`GET /profile/{userId}` after every change and when a commit changes the name
the user's own member events state (its follower subscribes, notes the stored
name, then reads the profile, so a rename committed in between is not missed),
exposes the policy's `FieldEditability`
for `displayname`, `avatar_url` and `m.tz`, and runs `setDisplayName` (an
empty name removes it where removal is offered), `removeDisplayName`,
`setPhoto`, `removePhoto` and "Share my time zone" (owner decision 7: off by
default, offered only where the policy lets the user set `m.tz`; on writes the
Mac's time zone, which is kept current when the Mac's zone changes or differs
at a refresh; the zone and the center `NSSystemTimeZoneDidChange` is posted to
come from the composition, `InterfaceParts.timeZone` through
`SettingsContext.timeZone` (`SystemTimeZone.system` in the running app, a zone
and private center a composition test sets); off removes the field; whether it is on is what the server's
profile holds, so every Mac of the user agrees) through `OwnerOperations`, each
ending in a typed `ProfileEditOutcome` (`done`, `notPermittedByServer`,
`tooLarge`, `unreadableImage`, `needsFullAccount`, `failed(ConnectionNotice)`);
a guest is offered neither the photo nor the time zone (`guest_access.md` lists
only `displayname`), and asking sends nothing. Another person's shared `m.tz`
is read through `AccountSession.sharedTimeZone(of:)` only when the account's
server advertises v1.16, which defines it (DESIGN [S13]'s decided exception). FabricAppRole's
`AdminModeration` (`AccountSettings.moderation`, for W14.8's person panel)
offers lock and suspend each only where `m.account_moderation` grants it and
only for users of the account's own server, reads their state and whois
through `AccountReads`, and runs `edge.adminModeration` through
`OwnerOperations`, with typed failures (`notAnAdministrator` for
`M_FORBIDDEN`, `notSupportedByServer` for `M_UNRECOGNIZED`).

Account departure (CR-W5-7). `account.deactivate` and `account.logoutAll`
end this device's session on the server, so the settings flow runs them
through `AccountDeparture` (FabricAccount): the confirmation dialog builds one
`DestructiveConsent` for the account, the departure refuses a consent for any
other subject before anything is sent, runs the operation as its intent in
the owner (FabricAppRole's `OwnerOperations` is the `AccountOperationRunner`,
UIA through the sheet), and when the intent succeeded enters the logout
journal (1.11) with that consent. The server's 2xx kills the token the
request carried, so another request (the sync loop's next poll) can have the
device's end recorded in the registry before the owner records the success.
The owner's teardown for that retirement starts no request and gives the
requests already on the wire at most 5 s to finish and record their answers
before the engine stops (`WireGate`, `AccountRuntime.wireSettleBound`): a
2xx on its way is recorded as the success it is, nothing is sent after the
retirement that was not already on the wire, and a parked or queued command,
having nothing on the wire, does not hold the teardown. The success may still
never be recorded: an owner that yields for another reason, or a request whose
answer comes after that bound, leaves the intent pending, and the next owner's
resend finds the token dead and parks it `signedOut`. So the departure also
watches the registry while the operation runs (`SessionWatch`; production
`RegistrySessionWatch`, the registry read again at every `accountsChanged`;
CR-W5-10). The registry does not say who ended the session: another device
or an administrator removing this one looks the same as the operation's
success. When the watch sees the session end as the operation's success would
end it (`retired(.deviceRevoked)` or the journal) while the intent's request
is in flight, the departure first gives the run 15 s on the process's clock to
answer by itself (`AccountDeparture.answerGrace`), so a success recorded just
after the end is confirmed with its receipt; when the session ends otherwise,
or the run has not answered by then, the departure cancels
the runner and awaits its answer, which `OwnerOperations` reads from the
intent's row after the cancellation (`OwnerOperationEnd.interrupted` with an
`OperationDelivery`; an answer the sheet gives after the cancellation is not
applied); when the runner ends first, the registry is read again (CR-W5-11).
A session that ended by the server destroying this device
(`retired(.deviceRevoked)`) or by the account entering the journal counts as
the departure only when a request that can take effect may have left: the
intent heads its lane with a request the engine may have sent
(`.mayHaveLeft`), or it ended in a way that follows a send (a park for
something other than the user, a failure other than the server's refusal, an
unreadable store). Its answer was lost or never recorded, so whether the
account was deactivated or the other sessions signed out cannot be told; this
Mac's session is gone either way, which is what the consent was for, so the
journal is entered with the same consent and the departure answers
`journalEnteredUnconfirmed` (only a recorded success answers
`journalEntered`), and the settings say that the server did not confirm it.
Nothing that can take effect left when the intent was never written
(`.held(.notWritten)`), waits for the user's answer to the server's challenge
(`.held(.awaitingUser)`: that challenge answered its latest request, which
therefore did nothing, and nothing goes out until the user answers), is
queued behind another intent of `.serial(.accountSecurity)` (`.held(.queued)`,
read with `IntentRecords.lanePlace`: a serial lane runs only its head and a
later row never moves ahead, so a queued row was never started), was
cancelled by the user, or was refused by the server (a request sent after one
that took effect carries a dead token, which ends the session, never in a
refusal). Then the device was removed some other way: the departure enters
nothing and answers `sessionEndedElsewhere`, so a user who signs out
everywhere because of a stolen device is never told it worked while the
other sessions survive, and the retired-session sheet takes over. A
retirement for another reason or a removal while it runs is
`sessionEndedElsewhere` too, and a departure asked for an account whose
session already ended sends nothing (`refused(.sessionAlreadyEnded)`). A
failed, cancelled or otherwise parked operation while the session exists
changes nothing local (`stayed`). Known limit: the window's authentication
sheet (`UIAStageModel`) answers only when the user does, so a departure whose
device is removed while the sheet asks settles once the user answers or
closes it (the answer is then not applied).

Departure progress and the user's Cancel (CR-W11-27, CR-W14-25). A departure
runs its intent under an `OperationTicket` it chooses (the intent's ID and
trace) through a `DepartureRunner` (`OwnerOperations`), so it can follow and
withdraw that intent: the runner tells `OperationProgress` after every commit
that touches the row (`notWritten`; `awaitingUser`, parked
`interactiveAuthRequired` with the server's challenge; `queued`, a live row of
`.serial(.accountSecurity)` ahead of it; `inFlight`, heading its lane with no
challenge stored), which `AccountDeparture.progress` and the `depart` callback
publish. `AccountDeparture.cancel()` withdraws the intent in the owner first
(`DepartureRunner.withdraw`, `IntentControl.withdraw`: a parked authentication
step or a row queued behind its lane, which the engine never started, is
removed, CR-W5-21; an intent whose request may have left is left as it is,
`DepartureCancellation.tooLate`) and only then cancels the run. A row the
cancel removed reads as `stayed(.ended(.cancelled))`, never as the success a
vanished row otherwise means, so a departure cancelled while queued never sends
later; a run that already ended queued or parked is withdrawn by the same
`cancel()` (the outcome sheet's Cancel Request), and a run the cancel raced
with its insert is withdrawn again once it answered. One departure runs per
`AccountDeparture` at a time (`refused(.anotherDepartureRunning)`). A
recorded success carries what the server said of the identity server's unbind
(`DepartureReceipt`): `account.deactivate` hands the answer's
`id_server_unbind_result` to the run through `OperationReceipts` (the owner's
memory, keyed by the intent's trace, at most 16 held; never stored), and a run
in another process reports `notReported`. `account.deactivate` sends `erase`
only when the user asked to erase, and only to a server that advertises v1.10
(`AccountManagementPolicy.deactivationErasure`; an older server is withheld),
and names the account's chosen identity server as `id_server`
(`UnbindTarget`), otherwise none, so the homeserver unbinds each address from
the server it was bound with.

Settings composition (R093, R018, R165, R095; CR-W11-28). FabricAppRole's
`AccountSettings` builds, besides the sessions, profile and security panes:
`accountSecurity` (`AccountSecuritySettings`: Change Password… with the
specification's SHOULD complexity checked before any intent and the current
password answering the server's `m.login.password` stage once; Sign Out of All
Devices… and Deactivate Account… through one `AccountDeparture` over
`OwnerOperations`, `RegistrySessionWatch` and the process's logout journal,
with its progress and `cancelDeparture()`), `contacts` (`ContactSettings`:
`GET /account/3pid`, adding by code or link with Resend in the same session,
finishing through `account.administrativeContact` add with the panes' sheet,
`notValidatedYet` for `M_THREEPID_AUTH_FAILED`, removing with `id_server` and the
unbind result, and "Let people find me" binding and unbinding at the chosen
identity server) and `presence` (`PresenceSetting`: the stored
`presence_outbox` choice, `sync.setPresence` with `online` or `offline`).
Every action asks `AccountManagementPolicy` first: on a server that supports
the OAuth 2.0 API the password and contacts open the account page
(`org.matrix.profile`, or the page itself), deactivation is a link only when
the page lists `org.matrix.account_deactivate`, signing out everywhere is never
offered, and another device's sign-out deep-links the first listed of
`org.matrix.device_delete`, `org.matrix.device_view` (both with `device_id`)
and `org.matrix.devices_list`; nothing is sent natively there. A guest is
offered none of these but the presence choice. The journal accepts a retired account and its server logout finds the token
ended (a 401 completes the step). `administrative_contact.yaml`'s binding and
unbinding are `account.administrativeContact` actions too (`bind`, `unbind`);
a bind takes its identity server and token from the identity session (1.37).

Failed account operations (C54, CR-W5-10). The settings that start an
`account.*` operation show its failure's reason and offer no Retry: another
attempt is a new operation with what the user enters then. So
`OwnerOperations.run` removes an account operation's intent once it read its
failure (`IntentControl.cancel` of the failed row, in the owner) and a failed
account operation never stays the failed head of `.serial(.accountSecurity)`
in front of the user's next account or identity operation. An account
operation a lock or suspension refused (parked `accountRestricted`) is removed
the same way (`IntentControl.dismiss`, CR-W12-72), and the settings end it as
`.failed(.accountRestricted(kind))`, so the owner's restriction release never
sends it again after the user saw it refused; an identity operation so refused
stays parked and its journal resumes when the restriction lifts. Identity
operations keep their failed intents (1.28: the user's retry resumes the
journal); `OwnerOperations.follow`, which `SecurityGateway` uses for them,
removes nothing. Known limit: an account operation that fails while no
window follows it (the app quit after submitting it) stays a failed head
until it is cancelled.

Reads and token requests (no intents, CR-W5-7): `AccountReads` reads one
device (`GET /devices/{deviceId}`), the account's contacts
(`GET /account/3pid`), and for a server administrator a user's whois, lock
and suspension state (`admin.yaml`); `ValidationTokens` sends the
non-idempotent validation-token requests (`requestTokenTo3PIDEmail`,
`requestTokenTo3PIDMSISDN`, and the "Forgot password"
`requestTokenToResetPasswordEmail`, `requestTokenToResetPasswordMSISDN`,
without a token), each with a fresh client secret and `send_attempt` 1, and
returns the `ThreePidValidation` they opened with the answer's `submit_url`
(a malformed one is a protocol violation). When the answer names a
`submit_url`, the server sent a code the user types:
`submit(token:for:hosts:trace:)` POSTs `{sid, client_secret, token}` there,
the code exactly as typed (`ValidationCode`, at most 255 code points), with no
access token, and only to an `https` URL on the homeserver, its declared
identity server or its authorisation server or to a local insecure
homeserver's own `http` address (`ValidationHosts`); another host is
`.untrustedSubmitURL` without a request, and the server's answers are typed
(`TokenSubmission`: validated, wrong code, session expired, too many
attempts). Without `submit_url` the result is `.validatesByLink`: the user
follows the link. An add carries `ValidatedContact(validation)` only after the
link was followed or the code accepted (CR-W5-13). `ValidationHosts` is the one
trust rule of every code Fabric posts: the 3PID add, the signed-out reset and
registration's `m.login.msisdn` stage (1.9), whose code goes through the same
`submit(token:for:hosts:trace:)`; the guest upgrade, login-token generation and
parked operations complete that stage in its fallback page and post none.

Signed-out password reset (`PasswordReset`, `Login/`, CR-W5-14): the sign-in
page draws "Forgot Password?" only where `probe(on:whenOffline:)` found it
(CR-W5-15, DESIGN 3.22): an anonymous `POST /account/password` with only a
fresh random `new_password` and no `auth`, whose 401 flows name the media
(`ResetMedia`: a flow of `m.login.email.identity` or `m.login.msisdn` alone);
any other definitive answer offers no reset, and a temporary one
(`ResetProbeAnswer.temporary`) is retried by the sheet. The sheet's
"Forgot Password?" then requests the token by email or phone, submits the
code when the answer named a `submit_url`, then sends the unauthenticated
`POST /account/password` with `new_password` and `logout_devices` (the user's
choice, default `true`; the new password is a `StrongPassword`, so the sheet
judges it with `PasswordStrength` first and a weak one is never sent,
`PasswordResetNotice.passwordWeak`, CR-W11-22): first without `auth` to learn the UIA session and
flows, then answering `m.login.email.identity` or `m.login.msisdn` alone
(the reset's own one-stage set, still needed although `SupportedAuthStages.fabric`
holds both stages: the reset can answer only the identity stage of the medium
it validated, so it needs a flow of that stage alone, where the general set
would take the first flow it supports, an email flow for a phone reset or one
that also needs a password the user forgot) with `threepid_creds {sid, client_secret}`. A server that still wants the stage
(`M_UNAUTHORIZED`) leaves the session usable: the user follows the link and
tries again without a new token. `M_THREEPID_NOT_FOUND`, `M_WEAK_PASSWORD` and
a server without that flow or wanting a token are typed outcomes. Every request
is anonymous; the reset stores no credential and never signs in.

Projections: none. Decryption results and the undecryptable index are
primary data (backbone 2.3); trust, authenticity, UTD reasons shown to users
and the configuration verdict are pure functions evaluated by readers.

### 1.35 Key sequences

Send in an encrypted room (C31, C34, C35, C38, C39, C41):

```
any process: CommandSubmitter.submit(send)                 inbox commit, echo from plaintext
owner: import → DC send intent (room lane)
  local: EncryptionService.decide → .encrypt                (unknown → DC fetches state, observation)
  local: prepareShares → outbound session valid? rotate? → key_share pending rows
         → queryKeys intents for dirty users, claimKeys for devices without sessions
         → SharePreparation.waiting(...) until fresh/claimed or the 10 s bounds expire
  local: Olm-encrypt m.room_key per device + commit successors + sendToDevice intent bytes   [COMMIT]
         SharePreparation.ready(session: ref, dependencies) recorded on the send
  remote: PUT /sendToDevice/m.room.encrypted/{txnId}      → key_share sent
  local: EncryptionService.encrypt(prepared: ref) → Megolm successor + ciphertext + txnId + watermark w   [COMMIT]
         (scheduled only when the PUT can go out at once, CustodyMirror.state == .writable included, 1.7)
         (row no longer holds ref or is retiring → sessionReplaced → back to prepareShares)
  remote: CustodyMirror.ensure(atLeast: w)                  (Keychain mirror ≥ w; usually already written)
          PUT /rooms/{id}/send/m.room.encrypted/{txnId}   (only after every share intent succeeded)
```

Handover with crypto in flight (C3, C8, C14):

```
agent owns; app launches → yieldRequested → agent finishes its segment (and an in-flight refresh), closes the writer
agent's CustodyMirror finishes its in-flight Keychain write before the writer closes
app acquires (generation g+1) → custody check (Keychain watermark ≤ store watermark) → EI first transaction:
  same boot session → nothing changes, gate stays confirmed
app sync starts at once; outbound proceeds at once; no session rotates
pending intents of the agent (same rows) resume with the same transaction IDs and ciphertext;
  a send between prepareShares and encrypt finds its prepared session still current and encrypts with it

first acquisition after a reboot (any process) → boot_session = current, gate pending, every outbound row retiring,
  key counter jumps to the next multiple of 2^32
confirmIdentity on .serial(.identityGate): GET marker → merge advanceMarker (marker watermark ≤ store, same store_id)
  → PUT {store_id, watermark} → read back → gate confirmed → outbound proceeds;
  every outbound session rotates at its next prepareShares, and a send prepared before the reboot re-prepares
```

Concurrent 401 in app and agent (C57):

```
app (owner) and agent (reader) both get M_UNKNOWN_TOKEN(soft_logout: true) for generation n
agent: tokenRejected → waitForOwner, submits refreshCredentials
app: TokenRefresher.refresh(after: n): fenced read (still n) → POST /refresh → commit n+1 → retry
agent: sees generation n+1 through data_version → retries; no second refresh exists anywhere
```

### 1.36 Guest accounts

Owner decision 13 (2026-10-16). A guest (`guest_access.md`) has no password:
its access token is its only credential, it may call only the module's list
(S12), and it may later become a full account. Fabric stores a guest as an
account like any other. A guest that vanished at quit would lose its rooms
for good (nothing can sign it in again, T5), the agent must own it so its
notifications arrive while the app is closed (REQUIREMENTS 9), and an
upgrade needs the store it upgrades. What differs is recorded in one place
(the registry's access), decides what the owner composes (the guest profile),
and is enforced where every request leaves the process (ES 1.3.7).

```swift
/// What an account may do on its server (registry `account.access`; EI 1.8).
package enum AccountAccess: Sendable, Equatable {
    /// A full account (code 1, the column's default).
    case member
    /// A guest (`guest_access.md`, code 2): only the module's list of operations.
    case guest
    /// A code a newer build wrote: not loadable by this build (backbone 3.8).
    case unknown(Int64)
}

/// The access of one stored token (FabricAPI `Auth/`, beside `CredentialRead`, because FabricAccount sits above
/// FabricAPI; `credentials.access`). FabricAccount maps `AccountAccess` onto it as it maps stages onto
/// `SignedOutReason`.
package enum TokenAccess: Sendable, Hashable {
    /// Any operation may carry the token.
    case member
    /// Only the operations of `guest_access.md` carry it (ES 1.2.7); also any code this build does not know.
    case guest
}

/// What a sign-in produced, as account creation takes it (1.9).
package enum AccountGrant: Sendable, Equatable {
    /// A full account's session from any sign-in method.
    case member(SignedInSession)
    /// A guest registration (`SignInFlows.signInAsGuest`, CR-W12-16) and the name typed on the guest page.
    case guest(GuestSession, GuestName)
    /// A full account's session that a guest's upgrade produced on another device (`upgradedOnNewDevice`): the row
    /// records the guest's key in `replaces` and becomes `active` in the compare-and-set that retires that guest (1.8).
    case replacingGuest(SignedInSession, AccountKey)
}

/// The display name typed on the guest page (ES 1.4.7).
package enum GuestName: Sendable, Equatable {
    /// Nothing typed: the name the server gave the guest stays.
    case serverDefault
    /// Queued in the store's creation transaction as an `edge.profileEdit` intent (`set` of `displayname`), sent once the
    /// owner runs.
    case typed(UserText)
}
```

| Rule | Mechanism |
|------|-----------|
| The account's access | Registry column `access INTEGER NOT NULL DEFAULT 1`, added by the registry module's first migration step; a row written before the step is a member. The access is not a stage (1.8). `RegisteredAccount.access` carries it to every reader: `OwnershipCoordinator` builds `AccountContext.access` from the row it re-reads under the lock (PN 1.3.2), the window's `AccountSurface` derives `AccountCapabilities` from it (ES 1.4.7), and `ProcessRuntime.ownable` and `AgentStanding` treat `unknown` as not loadable. |
| The token's access | `credentials.access` (EI's account module, same release): the `TokenAccess` of the token the row holds, written in the transaction that stores the token; a code this build does not know reads as `guest`. `CredentialRead.token(_:_:_:)` carries it, so the coordinator applies the guest rule to exactly the requests that carry a guest token, in every process and on every path (ES 1.3.7), and the pending-logout Keychain item records it for a guest's post-wipe leaves (1.11). |
| Order of the two | The credentials become `member` before the registry does (upgrade steps 4 and 5 below), so a registry `member` always has member credentials; the opposite pair (guest row, member token) only ever runs the smaller guest profile with a token that may do more, which is safe. Nothing writes `member → guest`. |
| Older builds | The release adds migration steps to the registry (`account.access`, `account.replaces`, `pending_guest_leave`) and to the account store's `account` module (`credentials.access`, `identity_binding.gate_basis`, `guest_upgrade`) and `e2ee` module (`retired_salvage`, `held_signature_refusal`, 1.11, 1.12). An older build fails `schemaTooNew` on every store this release opened (backbone 3.8, PN 1.4), so although it reads a guest's registry row as a member's, it can never own a guest. Its registry writes would still be wrong for a guest's logout: a guest's journal runs its post-wipe steps without opening the store (1.11), and an older `RegistryJournalRunner` (an old agent outliving an update, PN 1.4) would send `/logout`, which the module does not list, then delete the row and the Keychain item without the leaves, orphaning the `pending_guest_leave` rows. So a guest's journal steps are stored under their own payload codes (5 to 8), which an older build decodes as `AccountStage.unknown` and never advances (1.11); this holds for an old agent that opened the registry before any guest existed, because the decision is made per row at every read, not once when the database opens. No `min_writer_build` is raised: the registry's bound stays as backbone 3.8 sets it, and an older process keeps writing every member row as before. One case remains: an older app the user reinstalls (a downgrade) could enter a guest's removal under the member codes; it cannot open the guest's store, and such a journal may send `/logout` with the guest token and no leaves. A downgrade is the user's own act, and this is accepted (residual risks below). |

Creation (1.9): `AccountCreation.create(for: .guest(session, name))` writes the
row with access `guest`, the credentials with access `guest`, the identity
binding with `gate = confirmed` and basis `localEvidence` (no
`e2ee.confirmIdentity` intent), `olm_account` with its first key upload, and
the bootstrap checklist (1.12), in production's order (1.9). Guest sign-in sends `kind=guest` with only
`initial_device_display_name`: the server ignores everything else (S12), so
no refresh token is asked for (tuwunel would issue one, T5) and no device ID
is chosen. It is offered only where the legacy registration API may be used
(S14) and the server advertises v1.2 or later (`SignInOptions.guest`, which the
method page reads, ES 1.4.3): the guest profile follows the
v1.2 list (any event type through `PUT /send`, `PUT /state`, `whoami`), and
from v1.2 on `whoami`'s missing `is_guest` means a full account (S12), which
the upgrade reads below. The entries the module added later (the
authenticated media reads in v1.12, deleting the display name in v1.16) are
used only on a server that advertises their version: `GuestAdmission` records
each entry's version and the guest's capabilities and media locator read it
(ES 1.2.7). Discovery cannot tell whether the server registers
guests, so a refusal ends as `SignInFailure.methodNotOffered`. A name the user
typed on the guest page (`GuestName.typed`) is queued by the app's store step
(`AppStoreCreation`) in the creation transaction as an `edge.profileEdit`
intent (`ProfileEditOperation.set(field: "displayname", value:)`, the existing
profile writer, `EdgeOperations.swift`), so the guest's owner sends it once it
runs and a kill before then still sends it. The creation-time
`IntentCreator` registers that kind (`AccountOperationKind<ProfileEditOperation>`)
beside `UploadKeysKind`, the only kind it registers today; like the key
upload, it is only created there and runs in the owner.

The guest profile, EI's part (DC 9.10 and PN 1.3.7 give the rest). Every kind
and command handler of 1.34 stays registered, so a creator never meets an
unregistered kind and no command row holds a lane (backbone 4.2); what the
profile changes is which work is composed:

| EI work | In a guest owner |
|---------|------------------|
| `e2ee.uploadKeys` (device, one-time and fallback keys), `queryKeys`, `claimKeys`, `sendToDevice`, `repairChannel`, `CompleteShares`; `redecrypt`, `importBundle`, `exportKeys`, `importKeys`, `prune` | composed as for a member; every request is on the list (S12). `importBundle` downloads the bundle through the account's `MediaLocator` (ES 1.2.5, 1.2.7), never by naming an endpoint: a guest uses the authenticated download only on a server that advertises v1.12 or later and the legacy read, which carries no token, below it (a member's generation follows v1.11 as before) |
| `e2ee.requestKey` | registered, never created: the guest profile's key-request policy is `none`, because a guest has no device to ask (1.22) |
| `e2ee.answerRequests` | composed: it closes incoming requests without sending, since every requester is another user (1.22) |
| `CrossSigningDriver`, `CrossSigningReadinessLoop` | not composed: a guest has no cross-signing identity and no secret storage |
| `BackupDecidedDriver`, `BackupDecisionLoop`, `BackupFetchRetriesLoop`, the `m.key_backup` hand-over to the backup state (`KeyBackupPreferenceIngest.ignored`) | not composed: a guest has no backup, so `backupDecided` stays pending and `m.key_backup` is only stored (CR-W8-14) |
| Verification (the flow machine, `VerificationRoomSends`, the deadlines hook) | composed: SAS with other people's devices, accepted by either transport and started in a joined direct chat or else by to-device messages, ending in pins on this Mac (1.24) |
| `e2ee.identityOperation`, `e2ee.uploadSignatures` | registered, never started: no identity operation is offered, and a guest's verification holds no key to sign with (1.24) |
| `e2ee.confirmIdentity` | registered, never created: the gate is confirmed from local evidence (1.7) |
| `e2ee.readBackupVersion`, `e2ee.backupFetch` | registered, never created: the decryption sources' backup status is `KeyBackupStatus.unavailable`, so an undecryptable event has neither a backup nor a device to ask (residual risks below) |
| `e2ee.shareHistory` | registered, never created: a guest invites through the state write (DC 9.10), but a bundle is an encrypted file it would have to upload, and the media upload is not on the list, so a guest's invitee gets no shared history and the invite carries no `mustAttemptFirst` dependency (D7; `DataCoreProfile.inviteHistory` is `noBundle`) |
| jobs `e2ee.backupUpload`, `e2ee.backupRestore`, `e2ee.answerSecrets`, `e2ee.salvageRetired` | not registered: a guest has no backup and no secrets, and salvages no retired store |
| `account.renameDevice` | composed (`PUT /devices/{deviceId}` is listed) |
| `edge.profileEdit` (FabricAccount's `ProfileEditOperation`, account-security lane) | composed for `displayname` only, the one profile field the module lists: `set`, and `remove` on servers that advertise v1.16 or later; any other field is not offered (ES 1.4.7) and a command for one is refused at its request (ES 1.3.7). The guest page's typed name is its first intent, queued at creation |
| `account.deleteDevices`, `changePassword`, `deactivate`, `logoutAll`, `administrativeContact` | not offered (ES 1.4.7); a command that arrives anyway is refused at its request (ES 1.3.7) |
| `getKeysChanges` | never asked (1.14) |

Credentials and endings. A guest refreshes as 1.10 says when its server
issued a refresh token (`POST /refresh` needs no access token). Nothing can
answer a guest's soft logout or revocation, because a guest cannot sign in
(T5): `softLoggedOut` and `retired` guests offer only removal (ES 1.4.7),
except after an interrupted upgrade (below). While an upgrade is in flight
(a `guest_upgrade` row exists), a definitive rejection in either role is
`softLoggedOut(.upgradeInterrupted)`, never `retired` (1.10 step 5): the
guest owner keeps syncing with the guest token during the whole UIA exchange,
and the agent may own the account after an app crash, so either can be the
first to see a token the upgrade replaced. Removal runs the logout journal
without `/logout`; its only possible server step is leaving the guest's rooms
when the user keeps "Leave conversations" on (1.11), which is not offered
while an upgrade is unresolved (below).

Upgrade. The spec defines the request (S12), not its result, and tuwunel does
not implement it (T7), so the journal checks what the server did instead of
assuming it:

```swift
/// The upgrade journal, one row in the account store (EI's account module).
package enum GuestUpgradeStep: Sendable, Equatable {
    /// Committed before the attempt's first `/register` request.
    case requested
    /// The upgraded token is committed with access `member`.
    case credentialsCommitted
    /// The server answered for the same user on another device: committed before that device's account is created,
    /// so recovery can finish the creation and the guest's retirement (step 3).
    case answeredOnAnotherDevice(DeviceId)
}

/// How one upgrade attempt ended (shown by ES 1.4.7).
package enum GuestUpgradeOutcome: Sendable, Equatable {
    /// Same user, same device: the account is now a member in place.
    case upgraded
    /// Same user, another device: that device is signed in as a new account, the guest store retires.
    case upgradedOnNewDevice(SignedInSession)
    /// The server made another user: it is added as a separate account, the guest is unchanged.
    case separateAccount(SignedInSession)
    /// The server does not upgrade guests (`M_USER_IN_USE`, `M_GUEST_ACCESS_FORBIDDEN` or `M_FORBIDDEN` before UIA,
    /// a server that prefers OAuth, or one whose `whoami` does not report this guest as `is_guest: true`); nothing
    /// changed.
    case notOffered
    /// The server answered for the same user and device, but `whoami` with the answered token says `is_guest: true`.
    case notUpgraded
    /// The user abandoned the exchange, or it failed before any request that could complete it was sent; nothing changed.
    case failed(SignInFailure)
}
```

| Step | Where | Effect |
|------|-------|--------|
| 1 | app, in the owner | First `GET /account/whoami` with the guest token: only `is_guest: true` lets the attempt go on. Any other 200 ends it `notOffered` with nothing written, because that server's `whoami` cannot tell this guest from a full account, so neither step 4 nor the recovery below could read its answer; the check keeps the recovery's reading of a missing field (a full account) from resting on an untested server. A transient failure ends `failed`; a rejection is handled as any (1.10), since no row exists yet. Then one fenced, power-safe transaction writes `guest_upgrade = requested` before any `/register` request (commit before act, backbone B3). |
| 2 | app | `POST /register` with `guest_access_token` (the guest's current token), `username` = the guest's localpart, the password (which the upgrade sheet judges with `PasswordStrength` before anything is sent, as registration does, so a weak one never starts an attempt; `M_WEAK_PASSWORD` shows the weak-password notice, CR-W11-22), `device_id` = the guest's device (the live device whose store and keys continue, as in 1.11's same-device re-login, so C9's new identity keys under an old device ID cannot arise), `inhibit_login: false`, `refresh_token: false`, driven by the UIA engine of 1.9 (registration token, terms, email, fallback pages). A server whose `m.login.sso` flow sets `oauth_aware_preferred` gets no request and the attempt ends `notOffered` (S14); a `GET /login` that cannot be read says nothing about the server, so the attempt ends `failed` with that failure and nothing written. `RegisterRequest` gains `guestAccessToken` (FabricAPI; `registration.yaml`'s schema lacks it, S12). `M_USER_IN_USE`, `M_GUEST_ACCESS_FORBIDDEN` or `M_FORBIDDEN` before any stage end `notOffered`; an exchange the user abandons, or one that fails before a request that could complete it was sent, ends `failed`; both delete the row. A request whose outcome is unknown keeps the row, and the recovery check below runs at once; a gateway's 502, 503 or 504 on that request counts as unknown, since the server behind it may have finished the upgrade. |
| 3 | app | The answer's user differs from the guest: `separateAccount`, created through `AccountCreation` as a member, the guest untouched, the row deleted. Same user, another device D: `upgradedOnNewDevice`, in this order. (a) The guest owner commits `guest_upgrade = answeredOnAnotherDevice(D)` before anything else happens (commit before act). (b) `AccountCreation.create(for: .replacingGuest(session, guest))` runs 1.9's steps 1 to 6 for D in production's order: D's row at `creating(creatingKey)` with `replaces` = the guest's key, the sealing key, `creating(creatingStore)`, the store renamed into place, the binding, the custody check, and the creation transaction with D's credentials. That transaction is D's commit point: before it D's tokens exist only in memory. (c) Only after it, in place of 1.9's step 7, one registry compare-and-set over both rows: D `creating(creatingStore) → active` and the guest `active` or `softLoggedOut` → `retired(.replacedAtUpgrade)` (1.8), then `accountsChanged`. The guest's owners yield (a retired row is never owned) and D's owners acquire, so the two are never ownable together and the guest store is already retired when D's owner first looks for salvage sources; the journal row stays in the retired store, which nothing writes again. D's first owner salvages the guest store as 1.11 states for every retired store of the user: `e2ee.salvageRetired` imports its inbound sessions and copies its `verified` identity pins where the new store pins the same master key or none (signed later by `heldVerificationsSigned`, step 6), once, and again after a kill or a failed chunk until it is recorded done; DC's `sync.carryHeld` publishes the read positions and direct chats the guest held on the Mac (DC 9.10); and `retiredSessionsOffered` offers the guest's old device for removal (1.12), which the account's new password can now answer. A kill, or a failure without one (the custody check of 1.9 step 5 meeting a Keychain that needs interaction, a disk error), before D's creation transaction commits loses D's tokens; after it, D is left to be finished. The journal row stays either way, and D's row is resolved by 1.9's `CreationRecovery` from D's own commit point: at once after a failure, at the next app launch after a kill, and by the guest's recovery below if it comes first. A committed creation gets the compare-and-set of (c); an uncommitted one is undone, and the guest's recovery then continues the account on the guest's own device, which the server made a full account's too. |
| 4 | app, in the owner | Same user and device: `GET /account/whoami` with the new token. `is_guest: true` ends `notUpgraded` (the new token is committed with access `guest`, the row deleted). `is_guest: false` or no `is_guest` is a full account (`whoami.yaml`: a missing field means a non-guest, and guests exist only on servers that advertise v1.2, 1.9): the continuity check of 1.11 runs (own `/keys/query` lists this device with identical Ed25519 and Curve25519 keys), then the owner's `TokenRefresher`, the only writer of credentials (1.10), commits the new token as the next generation with access `member` and `guest_upgrade = credentialsCommitted` in one fenced transaction. This holds whether the stage is `active` or `softLoggedOut(.upgradeInterrupted)` (a rejection of the guest token seen during the exchange, 1.10). A failed continuity check is handled as 1.11 states (the new token logged out, the store retired `deviceRevoked(.keysMissingAfterReauth)`), and the sheet offers to sign in with the new password as a new session. A check that could not be made ends nothing (1.11): the journal row stays for the recovery, and Try Again with a row runs the recovery first, so it reports what the server did instead of starting over. |
| 5 | app | `AccountRegistry.transitionAccess(key, from: seq, to: .member)`, which moves `softLoggedOut(.upgradeInterrupted)` to `active` in the same compare-and-set, then `accountsChanged`. |
| 6 | both roles | The coordinator sees the access change and re-composes the owner by teardown and re-acquisition (PN 1.3.2, `YieldReason.accessChanged`); running work is never re-composed in place. The member owner's first EI transaction deletes the row and, finding gate basis `localEvidence`, makes the gate pending with its `e2ee.confirmIdentity` intent, whose confirmation writes the marker and the basis `serverMarker` (1.7), and the checklist's `crossSigningReady` and `backupDecided` are evaluated as after a first sign-in; the password stays in the sheet's memory so a cross-signing upload that asks for UIA right away is answered without asking again (ES 1.4.7). A former guest publishes no master key, so `crossSigningReady` bootstraps one silently (1.28). Once that item is done, the checklist's `heldVerificationsSigned` (1.12, in every store) signs, with the new user-signing key, every `verified` pin whose master key carries no valid signature by it: the people the guest verified by SAS, whose pins carry no signature of ours (1.24). Each goes through `e2ee.uploadSignatures` and is read back as in 1.24 step 1, so those verifications reach the account's later devices; a pin that changed meanwhile is `verifiedThenChanged` and is not signed. In D's store after `upgradedOnNewDevice` the same item signs the pins salvaged in step 3: the readiness loop re-checks the item after salvage's commit even when it is already done (1.12), so the order of salvage and the cross-signing bootstrap does not matter. DC publishes what the guest held locally (DC 9.10). The user ID, device ID, `AccountKey`, store, Olm account and inbound sessions are unchanged. |

An attempt that ends `notOffered`, `notUpgraded`, `separateAccount` or
`failed` while the stage is `softLoggedOut(.upgradeInterrupted)` confirms the
stored token with `GET /account/whoami` before it deletes the row: 200 returns
the stage to `active` (the rejection was not the upgrade's, and the server
still knows the token), 401 retires the guest `deviceRevoked`, which leaves
only removal.

Recovery. The app checks the row whenever it acquires the account, and at
once after an attempt that failed with its row in place; never while an
attempt of that guest runs in the app, since one guest's attempt and recovery
run one at a time in the app's `GuestUpgrade`. A new device's row that
`replaces` the guest does not wait for the guest: `CreationRecovery` resolves
it at every app launch before any acquisition (1.9), so a guest that is never
acquired again (retired by its custody check as `copiedFromAnotherMac`,
`rolledBack`, `sealingKeyLost` or `storeMissing`, or removed) cannot leave
D's tokens behind a `creating` row; when D is committed, D becomes `active`
and that guest keeps its reason (1.8). The agent
never runs the upgrade or its recovery: it keeps the guest profile, its
requests follow the token's access, and a rejection it sees while the row
exists moves the account to `softLoggedOut(.upgradeInterrupted)` (1.10), which
the app's next acquisition finds together with the row (PN 1.3.2 acquires
`softLoggedOut` rows).

| Row found | Check | Result |
|-----------|-------|--------|
| `requested` | `GET /account/whoami` with the stored token | 200 with `is_guest: true`: not upgraded; the row is deleted and a stage `softLoggedOut(.upgradeInterrupted)` returns to `active`. 200 with `is_guest: false` or without the field: the server upgraded in place and kept the token (a missing field means a non-guest, as in step 4), so step 4's continuity check and transaction run with that token, then step 5. 401: the server replaced the token, so the account is `softLoggedOut(.upgradeInterrupted)` (already, when a role saw the rejection first), whose re-authentication is the same-device password sign-in of 1.11 with the password the user chose (its continuity check included) and ends in step 4's transaction and step 5. A refused sign-in asks again, since the password may be mistyped, and removal stays offered beside it; the row stays until one of them succeeds. |
| `credentialsCommitted` with the registry still `guest` | none | step 5 |
| `answeredOnAnotherDevice(D)` | the registry row whose `replaces` names this guest, and, when it is `creating(creatingStore)`, 1.9's read of its commit point (the `credentials` row, read without the key): committed, not committed or unknown | The guest is being acquired, so it is not retired and the compare-and-set of step 3 (c) has not run: D's row, if any, is still `creating` (the launch's `CreationRecovery` usually resolved it already, and then there is no row). Committed: D is finished with that compare-and-set, so this guest retires and its owner yields; D's owner then salvages and carries over as in step 3. Not committed (no row; `creating(creatingKey)`; `creating(creatingStore)` whose store is absent, which only `ENOENT` shows (1.9), unbound, or bound without the creation transaction): D's tokens were never stored. D's creation is undone (1.9: store files, item, row, each tolerating "already gone"), and only then is the journal row rewritten to `requested`, so a kill during the undo repeats it. That row's check runs next: the server did make the user a full account, and the guest's own device is a device of that account, so a kept token answers `whoami` without `is_guest` and the account continues on its own device through step 4's continuity check and step 5; a revoked one gives `softLoggedOut(.upgradeInterrupted)` and the same-device password sign-in. D stays in the server's device list without keys and is offered for removal under "Other sessions" once the account is a member. Unknown (D's store could not be opened or read): nothing changes, D's row and the journal row stay, and the guest runs on as a guest whose upgrade is unresolved; the next launch, acquisition or removal reads again, and an unreadable store is never undone, since it may hold D's tokens. Either way at most one ownable account of the user remains on this Mac. The recovery reads which side of D's creation transaction a kill fell on from that transaction's own rows, never from which files exist: the store file is in place from 1.9 step 3, before the binding and the credentials. |

Removal during an upgrade. Remove Guest Account… is unavailable while an
attempt or the automatic part of its recovery runs in the app (from Continue
in the upgrade sheet to the outcome, step 3's account creation included, which
cannot be cancelled once the server issued a session, CR-W11-10); it returns
when they end, and stays beside the password sign-in a recovery may end in.
The upgrade is unresolved while the guest's store holds a `guest_upgrade` row
and no `active` registry row `replaces` the guest. A guest that an `active`
row replaces (retired `replacedAtUpgrade`, or retired for another reason
before its new device was finished, 1.8) is the old session of that account:
its journal row stays in a store nothing writes again, the upgrade did
finish, and its removal is that of old session data (below). While the
upgrade is unresolved, the confirmation uses the interrupted-upgrade sentence
and offers no "Leave conversations", because the guest token may already act for the full account
and a leave acts on the user (1.11). On confirmation the app (`GuestRemoval`,
which the Accounts pane's model calls before the logout journal) first
resolves a registry row that is still `creating` and whose `replaces` names
the guest, by 1.9's rule; it never touches a row that is already `active`. A
committed creation is finished with step 3 (c)'s compare-and-set, which
means the upgrade had in fact completed: nothing is removed, Settings shows
the new account, and the guest's store becomes that account's old session
data, removable with its own consent. An uncommitted one is undone. One whose
store cannot be read is left for the next launch, and the removal goes on:
the guest leaves no rooms, and if D later reads as committed it becomes
`active` alone, since a `loggingOut` or deleted guest is not ownable (1.8).
Only after an undo, or with an unreadable row left, does the app enter
`stoppingOwners`. A kill between the two leaves the guest as it was, and the
next launch or acquisition recovers it. So a `replaces` row is resolved at
the latest at the first launch at which its store can be read, and a guest's
leaves are never sent with a token that may belong to a full account.

Old session data. A guest that an `active` row replaces is listed in
Settings › Accounts under that account's "Old session data", as its old
guest session (ES 1.4.7). Its removal runs
the guest's logout journal like any retired guest's: no `/logout`, no
"Leave conversations" (a retired guest never offers it, 1.11) and no
resolution step. Its confirmation says what is removed and that the account
goes on ("This removes the old guest session's data from this Mac. Your
account <user ID> is not affected."), and it names the keys at risk as every
retired store's does (1.11): sessions the replacing store has not yet
salvaged are lost with it.

Residual risks, accepted and visible. A guest's gate cannot see a revert of
both store and Keychain (1.7). A guest has no key backup, so its room keys are
lost with its store unless the user exported them (`e2ee.exportKeys` is
offered). After an upgrade the Matrix ID keeps the localpart the server chose
for the guest, because the spec requires that `username` (S12). A guest joins
only rooms its server can reach without `via` servers, because the listed join
has none (S12, DC 9.10); on tuwunel only rooms its server is already in (T6).
A guest removed with "Leave conversations" turned off
stays a member of its rooms on the server, and its device stays in its device
list, since nothing can sign it in to delete it. A kill or failure between an
`upgradedOnNewDevice` answer and the commit of its new device's creation
transaction leaves that device on the server without keys, offered for
removal once the account is a member (recovery, above). A new device's store
that cannot be read keeps its row `creating` and the guest's upgrade
unresolved until it can be read. A guest removed while
its upgrade is unresolved leaves no rooms, even if the server never upgraded
it. An older app the user reinstalls could remove a guest as a member (Older
builds, above). A guest invites through the state write; a server whose state
write appends the invite without the federation invite (tuwunel, T6) delivers
it only to users of its own server and of servers already in the room, and the
invitee gets no shared history, since a guest cannot upload a bundle. Fabric
cannot see a lost invite, so the invite sheet shows a guest who invites
someone on another server a short hint that the invitation may not arrive and
that a full account can invite them reliably; it is not an error and blocks
nothing (ES 1.4.7).

Two member rows of one user on one Mac stay possible, as in production
today, where a member can sign the same account in twice through Add
Account; Settings lists both and the user can remove either (decided under
owner decision 13's delegation). The guest design adds one way to reach it:
while a new device's store cannot be read, the user makes the account a
member another way (a member sign-in of the guest's user, 1.9, or "Finish
creating your account" on the guest's own device, ES 1.4.7), and the store
later reads as committed. That row then becomes `active` alone, because the
compare-and-set of 1.8 retires only a row that is still a guest.

A guest's undecryptable events have fewer ways back. It has no backup and
neither sends nor answers key requests (1.22), so an event recovers only when
its key reaches this device by another route: a room key that arrives late
(the waiting event decrypts in the key's transaction, 1.20), the sender's
device sharing the session with this device again (which covers only the
indices from the one it shares), the history bundle the inviting member's
client shares when the guest joins by invitation (`e2ee.importBundle`, S6),
or a key file the user imports. Anything else stays undecryptable with its
usual reason, also after an upgrade, because the new full account has no
earlier device to ask either.

A room that stops allowing guests ends a guest's membership only when the
server sets it to `leave`, as the module requires of servers. tuwunel does not
(T6): there the guest stays joined, Fabric shows it joined and sends nothing
of its own (DC 9.10), and the guest keeps receiving and sending until someone
removes it.

### 1.37 The identity server session

The account's way to an identity server (`identity-service-api.md`; spec
client-server-api "Identity server account data"; owner decision 8;
CR-W5-19, CR-W5-20, CR-W12-84). ES 1.2.8 is the wire; this section is the
session that owns the token, the selection, the terms and the features that
use them. `IdentityAccess` (FabricAPI) is what its consumers see; the
`IdentitySession` actor (FabricRuntime) implements it in the account's owner
(`OwnerAssembly`, `AccountRuntime.identity`); the window reaches it through
`AccountSurface.identity` (`AccountIdentity` over `OwnerAccess`), which answers
`notOwned` while another process owns the account.

**Selection.** `IdentityServerSelection` (FabricSync) is read from the store
on every call, the account's pending `m.identity_server` edit laid over
(DC 13.2), never from the network:

| State | When | Effect |
|-------|------|--------|
| `notYetKnown` | the skeleton sync has not finished (no stream token), so whether `m.identity_server` exists is not known ("refrain from making requests to any identity server until the presence of `m.identity_server` is confirmed") | no identity request; work refuses `app.fabric.identity_server_not_chosen` |
| `unanswered` | the event absent, deleted (`{}`) or without `base_url` | the identity question is asked first; no identity request |
| `server(url)` | `base_url` an `https` URL | every request goes to that server |
| `disabled` | `"base_url": null` ("MUST be treated as though the user does not want to use an identity server") | no identity request; every token held is logged out and forgotten; work refuses `app.fabric.identity_server_off` |
| `misconfigured` | `base_url` not a string or not an `https` URL | no identity request; Settings offers to choose again |

Where the spec has a client use "whichever default value it normally would"
for an absent event, owner decision 8 has Fabric ask once per account instead,
the first time an email or phone feature is used, so nothing goes to a server
the user never agreed to. The question (`IdentityServerQuestion`) names the
server the homeserver's `.well-known` recommends (read anonymously from the
server name's hostname, as discovery reads it) and offers Use, Choose
Another… and Don't Use; the answer is written to `m.identity_server`
(`IdentityServerPatch.use(url)` or `.disable`, DC 13.3) so the user's other
clients follow it ("it MUST update the value of `m.identity_server`"). The
default is never written on the user's behalf. A change of the event by sync
or by another client is followed at the next call: a token held for a server
the account no longer uses is logged out (`POST /account/logout`, best effort)
and forgotten before any request.

**Checking a typed server** (`IdentitySession.check`, the question's Choose
Another… and Settings' Other…), in this order, each failure its own
`IdentityServerCheckFailure`: the text is an `https` identity URL
(`address`); `GET /_matrix/identity/v2`, the status check alone, never
`/_matrix/identity/versions` (`statusCheck`); a registration with a fresh
OpenID token (`registration`, the token it mints is kept); `/hash_details`
with that token, which must offer `sha256` or `none` (`hashDetails`,
`noSupportedAlgorithm`). A usable server says whether it looks up hashed or
only in clear text (`IdentityServerLookups`), so the unhashed warning comes
before the choice is written. Nothing is written to account data until the
user picks the server. `recommendation(trace:)` also gives Settings' "Suggested
by" item.

**Passive calls.** Opening Settings never registers, never requests an OpenID
token and never shows a sheet (DESIGN 3.24.2). Its find-me boxes look up with
`IdentityInteraction.passive`: only a token Fabric already holds is used; a
missing token, or one the server rejects, ends the call `.notRegistered`
without a new registration, and missing terms end it `.termsRequired` without
a terms request to the user or a `POST /terms`. `.none` (intents) may register
but never asks; `.user(presenter)` may register and asks.

**Token.** On first need the session asks the homeserver for an OpenID token
(`POST /user/{userId}/openid/request_token`, `openid.yaml`, issued on demand
like `DirectoryReader.requestOpenIdToken`) and exchanges exactly that body at
`POST /_matrix/identity/v2/account/register`. The identity token is stored
sealed in the account store's `identity_session` table (`account` module
version 3: one row per identity server, `token` sealed under the store's
sealing key with the server's URL text as row key, `unhashed` the clear-text
lookup consent), the same custody as the account's homeserver credentials:
never in the Keychain on its own, never in a command, intent payload or log
(`IdentityAccessToken` is unloggable, backbone 7.3). A stored token is
confirmed once per session with `GET /account`; a 401 (`identityTokenRejected`)
there or on any request is answered by one new registration and one more
send. The account logout journal carries the held identity tokens
(`PendingLogoutRecord.identity`) and logs out of each identity server after
the homeserver logout, best effort, never blocking the wipe; the tokens die
with the store.

**Terms.** A 403 `M_TERMS_NOT_SIGNED` reads `GET /terms`, picks each policy's
translation in the user's preferred languages (else `en`, else the first),
and subtracts the URLs already in `m.accepted_terms.accepted` (any language
of a policy counts as accepted). What is missing goes to the caller's
`IdentityInteraction`: `.user(presenter)` asks W14.9's or W14.10's terms sheet
(`IdentityTermsRequest`), `.none` (an intent step, nobody at hand) ends the
call `.termsRequired(request)` and the work refuses with `M_TERMS_NOT_SIGNED`.
On acceptance the session posts `POST /terms` with the accepted URLs and the
token, appends them to `m.accepted_terms` (`AcceptedTermsPatch.accept`, DC
13.3, every other member kept), and sends the original request once more; a
server that asks again (a policy added in between) gets one more round, then
the failure stands. Declining posts nothing and fails `.termsDeclined`. When
nothing is missing (accepted from another client) the URLs are posted without
asking.

**Lookups** (`IdentityLookup`, identity-service-api.md "Association lookup"):
`GET /hash_details`, then `POST /lookup` with its `pepper` and algorithm:
`sha256` whenever offered; `none` only when it is the only algorithm and the
user agreed for this account and this server (the shared "Send Addresses
Without Hashing?" sheet: Cancel sends nothing, Continue records
`UnhashedLookupConsent.given` through `recordUnhashedConsent(at:)`); until
then the lookup fails `.unhashedNeedsConsent(server)` without sending the
addresses. `M_INVALID_PEPPER` reads `/hash_details` once more and repeats once.
Each answer maps back to the `ThreePidAddress` the caller gave.

**Binding** (`identity-service-api.md` "Establishing associations",
`administrative_contact.yaml` `bind3PID`). `IdentityValidation` asks the
identity server for a validation token (`/validate/email/requestToken` or
`/validate/msisdn/requestToken`, a fresh client secret, `send_attempt` 1),
resends with the same client secret and a `send_attempt` one higher (the
sheet's Resend, so the session stays the same), and submits the code the user
received unchanged ("Clients must pass the token through without
modification"). The confirmed session goes into
`account.administrativeContact` `.bind(IdentityServerBinding(contact, server))`,
whose payload holds the identity server's sid, the client secret and the
server URL, never a token; its attempt takes `id_server` and `id_access_token`
from the session (`OperationContext.identity`), and a session refusal ends it
before any request with `IdentityRefusal`'s code (`identity_server_off`,
`identity_server_not_chosen`, `identity_server_changed` when the account moved
to another server since the validation, `M_TERMS_NOT_SIGNED`). An unbind
(`.unbind(medium, address, UnbindTarget)`) is the homeserver's request with an
optional `id_server` and is not gated on the selection: removing an address
from an identity server is what a user who turns identity servers off may
still want, and it sends nothing to the identity server itself.

**Invitations by address** (`AddressInvitations`; third_party_invites.md;
identity-service-api.md "Security considerations"). Each address is looked up
first: a bound one invites that Matrix user (`sync.membership` invite on the
room's lane, or the creation's `invite`); an unbound email address becomes a
third-party invitation (`sync.roomAdmin` `inviteByThirdParty`, or the
creation's `CreateRoomCommand.thirdParty`, DC 12.1); an unbound phone number
cannot be invited (identity servers store invitations for email only,
`v2_store_invite.yaml`) and says so. `ThirdPartyInvitee` holds the identity
server URL, the medium and the address; the `invite_3pid` object is built with
the session's credentials when the request is made, so no token reaches the
inbox, the intent or the store. Each address gets its result
(`invitingUser(user, receipt)`, `invitingByAddress(receipt)`, `notInvitable`,
`notRecorded`); the receipt is the command that carries the invitation (the
creation's, for a new room), which the sheet follows to the server's answer, a
refusal of the session included.

---

## 2. Failure-mode defenses

Each row names the mechanism that makes the failure impossible by
construction, why Element's attempt did not hold and why this one does not
share its fate, and the regression test. Test targets: `CT` FabricCryptoTests,
`ET` FabricE2EETests, `AT` FabricAccountTests, `IT` FabricIntegrationTests
(EI folder), `OT` FabricInteropTests (EI folder), `ST` FabricSystemTests (EI
folder). Counterparts are named per test; section 4 gives the oracle level.

### 2.1 Laws

| Law | Failure in one line | Fabric mechanism | Why Element's fix did not hold; why this holds | Regression test |
|-----|---------------------|------------------|-----------------------------------------------|-----------------|
| 1 | Room keys lost because the to-device position advanced before their effects persisted | `CryptoIngest` runs inside the batch transaction that compare-and-sets the position (backbone 2.2, 2.6); processing never awaits the network (1.16). | Element made to-device handling transactional per store and then added new sync paths (NSE, proxy, simplified sliding sync) that each acknowledged separately. Fabric has one acknowledging token and one transaction type; a new path cannot acknowledge without going through it. | `cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary` (IT, `CryptoEffectsCrashMatrixTests`, CR-W13-80: three room keys in one to-device unit, killed in process after each to-device event and at every other boundary; all three sessions stored from index 0) |
| 2 | Two processes advance the same ratchet from stale copies | Crypto APIs take `inout WriteTransaction` (E1); sealed crypto state is read inside the transaction that uses it and never cached (backbone 3.5); the generation fence rejects stale writers. | rust-sdk cached the Olm machine per process and cleared it on lock acquisition; each new process type reintroduced staleness. There is no cache to clear here. | `agentReceivedOlmSessionUsedByAppAfterHandover` (ST, `HandoverCryptoSystemTests` on a `ProcessRig`: tuwunel, nio; one handover between real `FabricHost` processes on manual clocks: the app shares its message's room key over the Olm session the agent stored, claiming no one-time key, and nio decrypts the message; nio's next room key, over the same session, opens the next message in the app. The in-process interleavings of a handover are BB-A7's `RotatedKeyHandoverSystemTests`, C8 and C41's `IndexReuseSystemTests` and PN-S3's `HandoverNotificationSystemTests`, which hands the inbound Olm ratchet over at `e2ee.afterToDevice` and at every other point of a delivery) |
| 3 | Key shares, uploads, resets and logouts lost or half-done after a crash | Every multi-step or must-succeed operation is an intent whose bytes commit before they leave (E2, 1.15, 1.13, 1.28, 1.11). | Element linked steps with in-memory promises and fixed each chain separately (to-device queue 2022, send queue 2024, reset 2026). Here the intent engine is the only way to issue a side effect. | `cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary` (IT, CR-W13-80: the key upload, the key shares and the sends killed at every boundary, the server's delivery and application of each request included) |
| 4 | Late keys never update previews, notifications, search | Decryption results are primary data marked `decryption`; every consumer declares it as an input; re-decryption runs in the key's own transaction or a chunked job (1.20). | rust-sdk fixed redecryption per view for two years and finally moved it into the event cache. Fabric never had per-view decryption. | `lateKeyUpdatesTimelineSummaryThreadQuoteAndLedger` (IT; tuwunel, nio, proxy delaying the key), `fourHundredForwardedKeysDecryptAtMostTwoHundredInline` (IT; 400 forwarded keys in one transaction each with waiting events: exactly 200 decrypt inline, notify candidates first, the rest are `redecrypt_mark` work drained in chunks) |
| 8 | Unknown treated as absent: locked Keychain, missing count, unknown encryption, loading identity | `CustodyRead`, `Knowledge<OneTimeKeyCounts>`, DC's tri-state `RoomEncryption`, `OwnIdentityState.loading` are enums; nothing destructive is automatic (E5). | Element mapped each tri-state into booleans and patched the cases one at a time (keychain 2026, counts 2021 and 2026, encryption state 2025). The types here have no boolean to fall back to. | `StoreCustodyTests/anUnavailableSecretStoreWritesAndDeletesNothingAndEveryReadReportsItsReason` (AT), `strippedEncryptionStateNeverSendsPlaintext` (IT) |
| 9 | Valid ciphertext or signatures rejected because of re-encoding or strict decoding | Signatures checked over the original bytes (backbone 8.4); wire models keep unknown fields; lenient non-security fields, strict security fields (1.4); one bad item never fails its batch. | Element iOS verified a reconstructed dictionary, so a new `fallback` field broke every fallback-key session (element-ios#5120). Typed views never re-encode signed objects. | `extraUnknownFieldsInKeysStillEstablishSessions` (OT; nio, vodozemac driver) |
| 10 | New identity keys under an old device ID after the store vanished | Store, sealing key, credentials and Olm identity form one unit; custody check (1.7); device IDs are never reused (1.9, 1.11). | Element moved stores out of caches and added consistency checks, but kept credentials elsewhere. Here credentials live sealed in the store, so they cannot survive it. | `deletedStoreNeverReusesDeviceIdentity` (ST; tuwunel, nio) |
| 11 | Backup resets and imports cost O(account) and block sending | `backed_up_gen` with O(1) version change; chunked jobs bounded by counts per transaction (1.33); streaming import and export (1.27, 1.31). | Element stored a per-session boolean and rewrote 400,000 rows in one transaction. There is no such column here. | `versionChangesWriteOneRowInStepsEqualAtOneThousandAndFortyThousandSessions` (counted steps, CR-W13-69), `uploadDoesNotDelaySends` (IT) |
| 12 | Crypto, Keychain or PBKDF2 on the main thread | FabricCrypto bulk entry points are `@concurrent`; Keychain calls run on the custodian's thread; the UI cannot import Security or CommonCrypto (backbone G5). | Element ran decryption and key derivation on UI threads (element-web#26488). The target graph forbids it here. | the structural fences of backbone 6.2, not a count (crypto and Keychain calls stay fenced structurally, CR-W13-141): FabricCrypto's bulk entry points are `@concurrent`, Keychain calls run on the custodian's thread (`KeyCustodian`), and the UI cannot import Security or CommonCrypto (backbone G5, lint L1), so a main-actor caller can only `await` them; a main-thread interval is a signpost and report figure that fails no test (backbone 6.2) |
| 13 | `/keys/query` storms and abandoned claims | Dirty-only queries, generation comparison, coordinator breakers and negative caches; typed `ClaimResult` with `transientFailure` retried, never "no keys" (1.14, 1.15). | Element re-queried failing users every sync (element-web#27867) and abandoned claims after one timeout (element-web#24138). Retry policy is central here. | `failingRemoteUserQueriedBoundedTimesWhenIdle` (IT; proxy `failures` entry) |
| 14 | Wall-clock deadlines in leases and retention | Persisted deadlines are server instants (E9); in-memory deadlines use monotonic clocks; no lease expiry anywhere. | Element used wall-clock leases and timers. | `clockJumpsChangeNoCryptoDecision` (ET; `TestTimeSource` ±2 h) |
| 15 | Security operations end in silent spinners | Every flow and operation ends in a typed terminal or parked state (E7); verification and identity operations have deadlines. | Element added UI affordances per stuck path. | `everySecurityActionReachesTypedTerminalUnderInjectedFailures` (IT; proxy) |
| 16 | Secret storage written from a stale copy clobbers another device | 4S documents written through DC's shared-document lane (read latest, write, read back) and only with typed patches that touch named entries; preconditions live in the patch or in a check step every write resumes from; the verdict re-judges after each write (1.25, 1.26, 1.28). | Element wrote account data from cached state. | `concurrentRecoveryKeyChangeIsDetectedNotClobbered` (IT; two Fabric devices), `concurrentResetDuringSecretWritesLeavesOtherDevicesSecretsIntact` (IT) |
| 18 | Several encryption decisions and secret stores drift apart | One `EncryptionService.decide`, one `SharingPolicy`, one `TrustGraph`, one `KeyCustodian` (E8). | Element iOS decided encryption separately on the image path (element-ios#5567). | `everyContentTypeUsesTheSameDecision` (ET) |
| 19 | Sends and key shares race per room | Room sends are serialized in the room lane; shares are dependencies of the send (1.18). | | `blockedSendsQueueInOrderAndDeliverAfterAcknowledge` (IT) |
| 21 | Thousands of key requests delay room keys | Requests and cancellations collapse into `incoming_request` rows before any answer is built (1.16). | Element processed 31,550 requests FIFO before room keys (element-desktop#1571). | `requestBacklogDoesNotDelayRoomKey` (IT; 5,000 requests and one key from nio) |
| 22 | Crypto performance regresses unnoticed | Counted tests of 1.33's rows; `FabricBench` times them into the release report (CR-W13-26). | Element had no budgets. | the counted tests of 1.33's rows; the `FabricBench` EI scenarios report the times and fail no run on a time (4.5) |
| 23 | UTDs undiagnosable; secrets in logs | Correlation IDs inside to-device content, hashed session IDs, typed UTD reasons, unloggable secret types (1.32). | Element added `org.matrix.msgid` in 2022 and redacted `Debug` per type after leaks. Leaks do not compile here. | `utdTraceableAcrossSenderAndReceiverLogs` (ST), BB-A17 |
| 24 | Locale-dependent handling of recovery input | Recovery keys decode with an ASCII alphabet and Unicode whitespace stripping; passphrases are used as their exact UTF-8 bytes; no locale APIs (backbone 8.6). | | `recoveryInputDecodesUnderTurkishAndArabicLocales` (CT) |

### 2.2 Critical failure modes

| Mode | Failure in one line | Fabric mechanism (impossible by construction because ...) | Why Element's fix did not hold; why this holds | Regression test |
|------|---------------------|-----------------------------------------------------------|-----------------------------------------------|-----------------|
| C3 (crypto side) | App and agent share crypto: stale sessions, lost to-device, refresh races | Only the owner holds a `FencedWriter`, so only it can decrypt with commit, encrypt, answer requests or refresh (backbone 3.4); no crypto cache exists to go stale. | rust-sdk added a lease lock and cache clearing (#3338) and the class returned with each new process type. The capability here is a type; a new process kind gets no path around it. | PN-S3's `handoverAtEveryPipelinePointLosesAndDuplicatesNothing` (ST, `HostRig`: a handover of each kind at every point of a delivery whose room key arrives over Olm; zero undecryptable, one identifier per message) and BB-A7's `newOwnerDecryptsARotatedRoomKeyWhereverItArrivesAroundAYield` |
| C6 | Store key in the Keychain lost, locked or overwritten | `CustodyRead` keeps `matched`, `mismatched`, `absent`, `unavailable` apart; `unavailable` never writes; items are created only for new stores and never overwritten; the item embeds the store ID and the store holds a key check, so a foreign overwrite (K5) is detected and never used; dialogs cannot hang a caller (K2, deadline). | Element Desktop read a locked keyring as absent, generated a default key and overwrote the real one; overwrite protection arrived only in 2026 (element-web#33986). There is no code path here that writes an item for an existing store. | `StoreCustodyTests/anUnavailableSecretStoreWritesAndDeletesNothingAndEveryReadReportsItsReason`, `KeyCustodianDeadlineTests/readsBlockedOnADialogAnswerInteractionRequiredExactlyAtTheLaunchDeadline`, `KeyCustodianItemTests/anItemAnotherProcessOverwroteIsAMismatchAndNeverReplacedByANewKey` (AT, Keychain double); `signedRebuildReadsSealingKeyWithoutDialog` (opt-in keychain suite) |
| C7 (crypto side) | Crypto store migrations brick the store | `e2ee` and `account` modules follow backbone 3.8 (numbered, owner-only, refuse newer); Fabric's own state codec is versioned per row, and an unknown codec version reads as `corruptRow`, never as a default. | Element migrated libolm pickles heuristically and broke on format changes (element-web#27447, #26837). Fabric has no foreign pickle format and no heuristic trigger. | `e2eeModuleFixturesMigrateAndDecrypt` (ET; checked-in fixtures, future fixture hash unchanged) |
| C8 | Several processes mutate crypto concurrently | E1 plus the fence; non-owners submit commands only (backbone 4.2). | Element iOS removed the share extension after two fixes (element-ios#7618). Here a second process cannot encrypt even if it tries: it has no transaction to pass. | `handoverAtEverySendPointNeverReusesAnIndexOrChain` (ST, `HostRig`, 15 cases: a yield, a quit or a death of the owner at each of `e2ee.afterOlmSuccessorBeforeCommit`, `e2ee.afterShareCommitBeforePut`, `e2ee.afterToDevicePutBeforeRecord`, `send.afterFreezeBeforePut` and `send.afterPutBeforeRecord`, then two sends by the successor in a room rotating every two messages; the Megolm index and Olm chain step of every ciphertext on the wire, parsed by the spec's format, carry one ciphertext each; the peer opens every message once) |
| C9 | Credentials survive while the store is lost; new identity keys under the old device ID | Credentials are sealed inside the store (1.6); a missing store yields `retired(.storeMissing)` and a new device login; device IDs are allocated fresh on every login (1.9). | Element moved stores out of `Library/Caches` and added checks, keeping tokens in a separate keychain; each platform found a new way to lose one half (element-x-ios#389, element-ios#2361). Here there is no second half. | `deletedStoreNeverReusesDeviceIdentity` (ST; proxy asserts no `/keys/upload` for the old device, new device ID, old device removed after scripted UIA, nio sees the removal) |
| C10 | Ratchet state and position not persisted atomically and durably | Successor states commit with their outputs and with the batch position; every commit is power-safe (backbone 2.4); logout and identity operations are journaled (1.11, 1.28). | Element relied on IndexedDB relaxed durability and non-journaled logout (element-web#35064). | `cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary` (IT, `CryptoEffectsCrashMatrixTests`, CR-W13-80; in process, docs/TESTING.md rule 5: one owner applies a batch of bob's three room keys over Olm with a one-time-key count below 25, runs the key upload, then imports two messages for a room whose session rotates after every message and runs their shares and sends; `CrashMatrix` kills it at every boundary, once and again in recovery: each EI effects point (`e2ee.afterToDevice(k)`, `afterKeyBatchGenerated`, `afterKeyUploadPutBeforeRecord`, `afterOlmSuccessorBeforeCommit`, `afterShareCommitBeforePut`, `afterToDevicePutBeforeRecord`, `send.afterFreezeBeforePut`, `send.afterPutBeforeRecord`), each commit, and the fake server's `net.beforeDeliver` and `net.afterApply` around every `PUT /sendToDevice`, `POST /keys/upload` and `PUT /send`; the server applies transaction IDs idempotently, as FakeServerModelInteropTests checks the model against tuwunel, and keeps what it applied under the crash world's root; invariants: the position is the batch's `since` before its commit and its `next_batch` after, bob's messages decrypted, placed and presented once with their sessions from index 0, the server holds one event per message and the 40 keys of one generated batch with no upload refused, bob (an `InProcessPeer` forked from the seed) decrypts each account message exactly once from one room key with no Olm or Megolm failure or replay, every `key_share` row `sent` or `withheld`, no unfinished intent; recording a request before sending it and committing the Olm successor after the `PUT` both fail it; the system and long variants are removed) |
| C11 | Lease locks fail under suspension | Backbone 3.2 (kernel lock and fence); EI holds no lease state of its own and no timer-renewed lock. | rust-sdk's lease row was outlived by suspended holders (#6404). | BB-A2 with an Olm-heavy workload |
| C12 | Two sync consumers for one device | Backbone 2.6, 3.3; EI's `CryptoIngest` is reachable only from the batch transaction. | Element's single-tab lock (2023) did not cover proxies and probes. | BB-A6; `secondAppCopyNeverDecryptsToDevice` (ST) |
| C13 | A restored or copied store rolls back Olm state | Host UUID binding; a custody watermark advanced by every outbound-crypto transaction and mirrored into the Keychain item before any output leaves the process, so any restore of the store alone is behind the mirror (read Keychain first, re-checked before acting); a server rollback marker checked once per boot session on its own automatic lane for restores of store and Keychain together; a boot-session change marks every outbound session retiring and jumps the key counter, containing the undetected window (1.7, 1.13, 1.19); `accounts/` excluded from backup. | Element only excluded files from backups and had no detection (element-web#3822). | `copiedStoreIsRetiredBeforeAnyOlmUse` (ST; `HostIdentity` double), `sameBootDirectoryRestoreIsRetiredBeforeAnyOutboundUse` (ST; copy the store directory, send 30 messages and upload one-time keys, restore it in the same boot session: retired, proxy sees no send, to-device or key upload from the restored store), `directoryRestoreWithoutLaterOutboundUseStaysUsable` (AT; no false retirement), `restoredStoreAndKeychainDetectedByServerMarker` (ST; snapshot of store and ephemeral secret store, 10 messages, restore with a changed boot session: retired, new login decrypts from backup), `bootChangeRetiresSessionOfSendPreparedBeforeSnapshot` (IT; a send held between `prepareShares` and `encrypt`, snapshot and boot change: it re-prepares on a new session, the vodozemac checker sees no index twice), `concurrentWatermarkMirrorNeverRetiresHealthyStore` (AT; custody read interleaved with a commit and its mirror write), `transmitWaitsForCustodyMirror` (IT; the Keychain double delays the mirror write: an encrypted send's PUT is issued only after the mirror reached the send's watermark, shown by racing the mirror's wait parking against a `PUT` of the send coming back once its row is sending: the wait wins and no such `PUT` was recorded; with the mirror held `unavailable` no send freezes bytes and a frozen one waits without parking, then goes out once after unlock; R2-INTEGRITY-03, R3-INTEGRITY-11) |
| C14 | Caches stale after another process writes | No crypto cache; reader caches keyed by store version (backbone 3.5); the only EI cache (`MegolmRatchetCache`) is keyed by session row version. | Element cleared caches on foreground and regeneration and missed cases. | BB-A7; `agentReceivedOlmSessionUsedByAppAfterHandover` |
| C15 | Running with a broken store or recording transient errors as permanent | `StoreFailure` classes (backbone 5.2): transient failures roll back the savepoint and are never written as UTD reasons; `corrupt` stops sync and encrypted sends; a failed share step blocks its send visibly (1.18). | Element Android kept sending without shared keys after AEAD errors (element-android#8785). Here the send depends on the share intent; no share, no send. | `keyShareWriteFailureBlocksSendVisibly`, `corruptStoreStopsEncryptedSends` (IT; store hook) |
| C29 | Store key inaccessible makes the store unreadable | Key created before the store; key check distinguishes wrong key from corruption; `waitingForKey` and `keyMissing` never wipe (1.6, 1.7). | Element added error messages only. | `keychainUnavailable30sThenOpens`, `itemNotFoundWithStoreKeepsStoreUntouched` (AT) |
| C30, C59 | Recovery wipes data on error | Retirement is recorded in the registry and keeps the store byte-identical; deletion needs `DestructiveConsent` (E5). | Element's default recovery was "start fresh" (element-web#34866, #35272). | `definitiveAuthAndStorageFaultsLeaveStoreAndKeyByteIdentical` (ST; invalid_grant, soft_logout false, newer schema, Keychain unavailable, all-500; store directory checksums and item value unchanged, device ID unchanged) |
| C31 | Encryption prerequisites wedge sending | Prerequisites are stored waits with bounds; after them, devices on slow servers get an `m.no_olm` withheld notice and a later share, so only they wait (1.17, 1.18); the identity gate runs once per boot on its own lane, and handovers rotate nothing (1.7). | Element waited synchronously on queries and claims for every device. | `blackholedClaimLeavesOtherRecipientsAtTheTenSecondBound`, `tenMessagesInFirstTwoSecondsAfterLoginAllDeliver` (IT; tuwunel, nio, proxy), `relaunchDoesNotRotateOrGate` (ST; 5 relaunches, one send each into a 2,000-device room driver: one session, no gate requests) |
| C34 | Encrypted pending events coupled to crypto state | Plaintext kept in DC's outgoing record; encryption is the owner's local step at transmit time after shares; ciphertext and transaction ID commit before the first attempt (1.17, 1.18). | Element encrypted before durable send and decrypted its own echo (element-web#27334). | `offlineSendFirstAttempt503KillRestartIdenticalCiphertext` (IT; proxy, nio decrypts) |
| C35 | Sending before the room's state is synced | `ownMembershipPending` and `membersIncomplete` waits (1.17); DC applies own membership changes immediately. | Element added wait-for-sync per flow. | `encryptedDmSentWithin10msNioJoinsLaterAndDecrypts` (IT) |
| C36 | One-time keys desynchronise | Never-reused key IDs, exact-bytes retries, one batch at a time, authoritative counts with staleness rule, one confirmation for omitted counts, pre-key before generation, deletion with the session (1.13). | Element patched ordering (2017), missing counts (2021), cache invalidation and a counter bug (2026); the epics recur because state was not transactional. Here every state change is a row in the batch or intent transaction. | `otkUploadResumesWithSameKeyIdsAfterKill`, `exhaustingOneTimeKeysThenFallbackStillDecrypts`, `omittedOtkCountTriggersOneConfirmationNotAStorm` (IT and OT; tuwunel, nio claims, proxy strips counts for 100 syncs, server count stays ≤ 100) |
| C37 | Olm sessions wedge and unwedging is incomplete | Read-modify-write in one transaction; successor committed before release; channel repair with `m.dummy` and re-share of active sessions, also without a prior session, rate-limited per peer (1.15); rolled-back stores never used (1.7). | rust-sdk re-shared only partially (2024) and did nothing without a prior session (#3427). | `killAfterOlmAdvanceResendsIdenticalCiphertext` (OT; vodozemac), `deletedOlmSessionTriggersDummyAndReshare` (IT; nio), `restoredStoreAndKeychainDetectedByServerMarker` |
| C38 | Encrypting for a stale recipient set | Complete member lists with own changes applied; generation-checked device lists; continuity-lost marks all dirty; 7-day revalidation; rotation on leave (1.14, 1.17, 1.19). | Element waited for pending queries case by case; each new sync mode reintroduced the gap (element-meta#3315). Continuity loss is one explicit input here. | `dmMessageSentImmediatelyAfterCreateIncludesInvitee`, `newPeerDeviceWhileStoppedReceivesKeysAfterInitialSync`, `staleDeviceListRevalidatedBeforeShare` (IT; tuwunel, nio, proxy) |
| C39 | Room event sent without its keys | Key distribution outbox rows committed with the Olm encryption; the send depends on the share intents and records the prepared session; `encrypt(prepared:)` refuses any other session (1.17, 1.18). | js-sdk added a persistent to-device queue (2022) but the room event was not linked to it; Android sent events without keys. Here the dependency edge is a row and the session it covers is part of the send's payload, so a rotation between share and encrypt sends the event back to sharing instead of out without keys. | `roomEventFollowsSuccessfulToDevicePut` (IT; proxy 500 ×3), `killAfterRoomKeyEncryptionDeliversDecryptable`, `offlineComposedMessagesAllDecrypt` (IT; nio), `handoverDuringHeldClaimSendsDecryptableEvent` (ST; proxy holds `/keys/claim`, handover, nio decrypts), `callEventAndMessageInOneRoomBothDecrypt` (IT; leave committed between them) |
| C40 | To-device acknowledged before durable processing | Backbone 2.2 and 2.6; serial processing; no network waits; `olm_seen` idempotence (1.16). | Element's token outran its queue in each new process. | `cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary` (IT, CR-W13-80; three sessions in one to-device unit, killed in process after each to-device event), `duplicatedSyncResponseIsIdempotent` (IT; proxy duplicates) |
| C41 | A second process reuses a Megolm index | Only the owner encrypts; successor committed before ciphertext; replay guard keyed by event ID (1.19, 1.20). | Element iOS fixed it twice and removed the features. | `handoverAtEverySendPointNeverReusesAnIndexOrChain` (C8's, above: each cut send is sent once, by whichever owner finished it), `replayedEventShownOnceNeverFlagged` (IT; sync twice and `/context`), `indexUseTableHoldsNoEventNidAndShrinksWithEviction` (IT with DC; evicting a range deletes its `megolm_index_use` rows and its `event_ref` rows, and a retained event's duplicate index is still flagged) |
| C56, C99 | Keychain unreadable read as "no session" | `CustodyRead` classification table; only `absent` with an absent store means no session; the UI role and the headless role are one code identity and read the same item without dialogs (K11, K12). | Element iOS read "not ready" as "no session" for years (element-ios#1643). | `agentLaunchWithKeychainUnavailableWaitsWithoutNewDevice`, `missingKeychainItemWithStoreOffersRecoveryAndKeepsStore` (AT, ST) |
| C57 | Refresh-token rotation races | Only the owner's `TokenRefresher` refreshes; re-read before refresh; `refresh_state = inFlight` committed before the request and replayed first by any next owner; new pair committed before use; generations on requests; proactive refresh at half-life from a persisted homeserver-clock schedule, so any owner refreshes at a quiet moment, never at wake; legacy logins ask for a refresh token and rotate through the same refresher (1.9, 1.10, CR-W4-14). | rust-sdk added a cross-process refresh lock and token hash (2023); js-sdk patched three times. A lock can be skipped; a missing `FencedWriter` cannot, and a persisted in-flight marker survives the kill a lock would not. | `concurrent401sProduceExactlyOneRefresh` (ST; OAuth session on tuwunel native OIDC, `refresh_token_reuse_grace = 0`, `refresh_token_reuse_revoke = true`: any double spend revokes the device and fails the test), `killBetweenTokenResponseAndCommitWithinGraceContinues`, `yieldDuringRefreshReplaysWithinGrace` (ST), `wakeWithExpiredTokenWaitsForStablePath` (IT; proxy flaps the path), `stoppedAgentPastTtlRereadsAndContinues` (ST; tuwunel `access_token_ttl = 5`), `proactiveRefreshFiresInTheAgentMemberAfterTheHandoverAtHalfLife` (ST; tuwunel `access_token_ttl = 120`: the app refreshes and quits, the agent acquires and refreshes once the server-time estimate passes `refresh_due_at`, the proxy sees no 401) |
| C58 | Transient failures end sessions; startup needs the network | Only definitive answers end a session, confirmed by `whoami`; OAuth metadata persisted; no network before the first frame (1.10). | Element mapped token-endpoint failures to logout (element-web#34834) and built the refresher with a network fetch. | `offlineLaunchPastTtlKeepsSession`, `tokenEndpointTransientFailuresNeverEndSession` (503, HTML 502, reset), `softLogoutTrueKeepsEverything` (IT; proxy, tuwunel) |
| C60 | Unauthenticated key sources and unknown senders | `SessionProvenance` on every session; forwarded keys only from own cross-signed devices answering requests; Olm payload checks; `sender_device_keys` stored; authenticity computed at read (1.16, 1.21, 1.23). | Element restricted forwards (2022) but froze shields at decryption time, so backup-sourced history stayed flagged. | `unsolicitedForwardedKeyIgnored` (OT; vodozemac driver as another user), `backupSessionUpgradesToAuthenticatedOnDirectKey`, `deletedDeviceMessagesKeepRecordedSender` (IT) |
| C61 | Untrusted markup and file names | Owned by ES (FabricRichText sanitiser, safe leaf names). EI's part: decrypted attachment plaintext is exposed only after the ciphertext hash matches (1.29). | | `tamperedAttachmentNeverExposed` (IT; proxy flips a byte) |
| C62, C86, C94 | Plaintext into encrypted rooms when state is unknown or lost | One decision from DC's sticky tri-state; `unknown` waits for a fetched state; unsupported algorithms refuse; every content type and the attachment path use it (1.17, 1.29). | rust-sdk moved to a tri-state in 2025 after years of boolean patches; Element iOS fixed the image path with a timing hack. There is no boolean and no second path here. | `strippedEncryptionStateNeverSendsPlaintext` (IT; proxy strips the event from sync and `/state`; text, image, reaction all `m.room.encrypted`, warning shown), `EncryptionTurnedOnHereTests` (unit; every kind sent between Turn On and its echo held a minute), `EncryptionTurnedOnRigTests` (system), `EncryptionTurnedOnCapabilityTests` (tuwunel and Synapse), `killBetweenCreateAndRemainingStateLeavesUnknown` (IT) |
| C63 | Secrets leak into logs | Backbone 7.3 types; EI's secret types listed in 1.32; recovery-key scan in export. | Element redacted `Debug` per type after leaks. | BB-A17 extended with the recovery key, secret-storage key, backup key and a marker body; `wrappersPrintNothing` (FabricCoreTests: every secret wrapper, `RecoveryKeyText` and `SecretBytes` among them, prints none of its text) |
| C64 | A malicious server weakens E2EE | Trust from cryptographic identity: an own device is trusted only under a master key this Mac holds or verified itself, never one the server merely lists (`OwnTrustedDevices`, 1.23), and a secret or forwarded key is checked again before each attempt to send it; non-cross-signed devices of users with identities get withheld notices; device key changes refused; sticky encryption; bundles only to cross-signed devices (1.14, 1.18, 1.30). | Element relied on server-provided device lists and membership. | `uncrossSignedDeviceOfVerifiedUserWithheld` (IT; vodozemac driver uploads an unsigned nio device), `serverChangedDeviceKeysRefused` (IT; proxy rewrites keys), `OwnDeviceTrustRelayTests` (IT; the relay swaps the published own keys before a request, over this Mac's self-signing key, while an answer waits for its claim, and while its send is held: a swap, a reset here, a sign-out), `aVerifiedOwnDeviceGetsTheSecretAndAnUnverifiedOneGetsNone` (CAP; tuwunel and Synapse) |
| C65 | Hand-written crypto hygiene | Constant-time compare and Base64 for secrets; low-order and zero key rejection; vodozemac limits; strict padding; unloggable secret types (1.3). | vodozemac fixed these by advisories; Fabric copies the decisions and checks them against vodozemac case by case. | `lowOrderAndZeroKeysRejectedLikeVodozemac`, `malformedInputsAcceptRejectAgreeWithVodozemac` (OT; Olm, Megolm, SAS, backup) |
| C66 | Secrets survive logout; logout non-atomic | Logout journal completing locally first, server logout from the registry journal (1.11); owners stop at `stoppingOwners`, the wipe takes its lease from its own process's coordinator and acquisition refuses accounts that are logging out; notifications are removed under the wipe lease, after which no owner exists to present; a reinstall without Application Support finds only an orphan item. | Element destroyed the key first, then waited on the network (element-web#35064). | `logoutWithoutNetworkWipesLocallyThenLogsOutServer`, `killAtEachLogoutStepCompletesWipe` (IT; tuwunel, proxy; the journal and the coordinator on test clocks, no time limit: the offline state, zero logout requests included, is read once the journal's work is idle at the coordinator's path gate, so a request that went out would have been answered first), `RegistryJournalStepTests/aReinstallWithoutApplicationSupportResumesNothingAndKeepsTheOrphanItems` (AT), `agentStandingByNeverOwnsTheAccountTheQuittingAppSignedOutAndTheWipeCompletes` (ST; sign-out confirmed while the agent's standby thread is blocked on the lock, app quits at once: the agent never owns the account, its journal runner wipes), `anOwnerYieldsAsALogoutAtOnceWhenItsAccountEntersLoggingOut` (IT; the owner of an account whose stage becomes `loggingOut(.stoppingOwners)` while a `/sync` response is flowing cancels it, runs no reconciler pass, finishes the mirror write and releases; no process acquires the account again, and `acquireForWipe` then obtains the lease without a second open), PN-S41 `logoutRemovesEveryNotificationOfTheAccount` (ST; notifications posted by both roles while nio sends throughout the logout: none of the account's identifiers survives the wipe, and none is added after `stoppingOwners`) |
| C67 | Cross-signing bootstrap and reset non-atomic | Journaled identity operations; generated material committed first; nothing destroyed before replacement confirmed, and the generated keys never dropped on a read after their accepted upload (step 3 reads again until it shows them, and keeps them when it never does); UIA as parked step; secret storage written only with additive or compare-and-set patches whose inverses compensate a concurrent reset; the published master re-read before every group of writes and after the default switch, and every write resumes from its check; the new keys never encrypted under the old key; the default switches seconds after the secrets are stored (1.25, 1.28). | Element's 2020 reset bug returned in 2026 (element-web#34642). The order here is data, not code paths, no slow step sits between writing secrets and switching to them, and no retry can skip a check. | `resetIdentityEndsAsTheJournalSaysAfterAHaltAtEveryStepOnTheKeyServer` (FabricRuntimeTests, CR-W13-121; production's identity operations, intent engine and store against `IdentityKeyServer`, an in-process server of tuwunel's MSC3967 and password-stage, signature, account-data and backup-version rules: a scoped `halt` kills the reset at each crash point `afterIdentityStep(k)` of the 13 steps and each compensation step, nothing after the point commits or reaches the server, and new engines resume the journal from the store alone; a Swift port of `checker.py`'s rules confirms published master equals the 4S copy, the default key decrypts every secret, no secret has a copy under another key, the backup is signed by the master key and the 4S backup key opens it, and a fresh engine afterwards sends nothing; the real-kill system variant is removed, CR-W13-103), `identityResetConvergesOnTuwunelAfterAHaltAtStepNineOrCompensationStepTwo` (IT; the same halt after step 9 and after compensation step 2 on tuwunel, judged by `checker.py`), `concurrentResetFromOtherDeviceAbortsBeforeDefaultKeyWrite` (IT; driver resets between steps 7 and 9), `concurrentResetDuringSecretWritesLeavesOtherDevicesSecretsIntact` (IT; driver resets between steps 5 and 7: its secrets under its key survive, ours are removed by compensation), `resetNeverEncryptsNewKeysUnderOldRecoveryKey` (IT; the old key held: the checker decrypts nothing new with it at any step), `lostDefaultKeyResponseThenOtherDeviceResetNeverSwitchesToStaleKey` (IT; proxy drops step 9's response while the driver completes a reset: compensation, default stays the driver's), `wrongUiaPasswordRepromptsWithoutPartialState` (IT; tuwunel UIA), `readsThatHaveNotCaughtUpAreReadAgainAndTheBootstrapSucceeds`, `readsThatNeverCatchUpEndUnconfirmedAndKeepTheKeys`, `anotherIdentityOnTwoReadsEndsSuperseded`, `aThirdIdentityPublishedJustBeforeTheUploadStandsAndTheBootstrapEnds` (a bootstrap never replaces an identity), `aThirdIdentityOnOneReadAtStepFiveIsReadAgainAndTheResetSucceeds`, `aLaggingReadAtStepFiveIsReadAgainAndTheResetSucceeds`, `readsAtStepFiveThatNeverCatchUpLetTheResetGoOn` (IT; the sender answers `/keys/query` after the upload with an earlier answer) |
| C68 | Verification reports success but the device stays unverified | `verified` only after signature read-back and validated secrets; secret requests are upserts in separate rows; `verifiedWithoutSecrets` keeps the result (1.24). | rust-sdk shared one transaction between the request insert and verification state; a constraint error failed both for two years (#6518, #6631). | `selfVerificationWithoutSecretsEndsTypedOverTheRelay` (IT; vodozemac driver as device A), `lostSignatureUploadAnswerIsUploadedAgainAndVerifiedOnlyAfterTheReadBack`, `refusedSignatureEndsTheFlowWithItsTypedFailureOverTheRelay` (IT; proxy) |
| C69 | Unverified-device policy drops sends | Policy outcome stored on the queued send; `blocked` parks in order with named users; followers wait (1.18). | Element X evaluated policy as an error inside the send path and lost the first of two messages (element-x-ios#3473). | `blockedSendsQueueInOrderAndDeliverAfterAcknowledge` (IT; driver changes a verified nio identity; two sends one after the other) |
| C70 | Security properties of verification and key acceptance | Keys fixed at start from stored server data; exact key-ID set; unverified own devices cannot verify; secrets only to own devices trusted under a master key this Mac holds or verified, checked again before each attempt to send them; forwards and bundles only from allowed senders (1.22, 1.24, 1.30). | Element's rules were implicit and spread over paths (element-web#25720). | `macNamingAKeyOutsideTheStartCancelsWithKeyMismatchOverTheRelay`, `macOverAKeyOtherThanThePublishedOneCancelsWithKeyMismatchOverTheRelay`, `freshUnverifiedOwnDevicesCannotVerifyEachOtherOverTheRelay`, `secretAskedByAnUncrossSignedOwnDeviceIsRefusedAndTheSignedOneGetsTheSeed` (IT; vodozemac SAS driver) |
| C71 | Secret storage and backup configuration drift | One aggregate, one verdict function, one repair per verdict, recomputed after repair; writer invariants (1.26); copies under non-default keys are a verdict of their own; Fabric's own reset never leaves its secrets under a non-default key for longer than steps 7 to 9 of 1.28, removes the superseded copies at step 11 and carries the backup forward without a restore at step 12; `resetBackup` keeps the old key in secret storage until the new version holds every key (1.27). | Element's detector and repair were computed differently and drifted (element-web#29164), and its reset wrote secrets long before switching keys. | `eachInconsistentConfigurationReportsVerdictAndRepairs` (IT; driver creates each configuration on tuwunel; Python checker confirms consistency), `resetIdentityCarriesBackupForwardWithoutRestore` (IT; 1,000 server keys, 10 local: after the reset the 4S backup key under N opens the unchanged version, which carries the new master's signature; no restore job ran and no version was created or deleted), `resetBackupKeepsOldKeyInSecretStorageUntilNewVersionHoldsEveryKey` (IT; restore and upload each held 10 minutes, checker reads 4S and both versions throughout: at every instant the 4S backup key under the default key opens a version holding all 1,000 keys; R3-NOTIFICATIONS-06) |
| C72 | Backup work freezes large accounts | O(1) version change; chunked upload, restore, import, export off the writer and off main (1.27, 1.31). | Element rewrote every row in one transaction behind a global save lock (element-web#26892). | `versionChangesWriteOneRowInStepsEqualAtOneThousandAndFortyThousandSessions` (steps equal at 1,000 and 40,000 sessions, CR-W13-69), `uploadDoesNotDelaySends`, `keyImportHoldsTheSamePeakBytesForAFileEightTimesLarger` (IT; the readers' bytes and the sessions held peak equally for a file eight times larger, CR-W13-85), `importMergesInTransactionsOfExactlyTheInjectedChunk` (IT; every transaction but the last merges exactly the injected batch, CR-W13-117), `killAtHalfUploadResumesWithoutReupload` (IT; proxy counts uploads) |
| C73 | Backups created, replaced or deleted unexpectedly | Versions created only by user operations with read, create, read-back, yield-to-winner; `M_WRONG_ROOM_KEYS_VERSION` re-reads; replacement only after full restore or consent with a count, and the old key stays in secret storage until the new version holds every key; an identity reset carries the backup forward instead of replacing it (1.27, 1.28). | Element's login path created versions (element-web#26814). There is no such path here. | `simultaneousBackupEnableYieldsOneVersion`, `freshLoginVerifiedByRecoveryKeyCreatesNoVersion`, `wrongRoomKeysVersionNeverCreates`, `resetWithServerOnlyKeysRestoresFirstOrNamesCount` (IT; two Fabric devices, proxy; the reset is `resetBackup`, since `resetIdentity` no longer replaces the backup) |
| C74 | Decryption storms | Persisted decrypted payloads; to-device and keys before room decryption; concurrent pre-decryption; session-indexed re-decryption, no scans (1.20). | Element re-decrypted history at every launch (element-web#13266). | `coldStartPerformsZeroDecryptions`, `backupImportDecryptsOnlyAffectedSessions` (OT, IT) |
| C95, C96 (decryption side) | Encrypted search misses events whose keys arrived late | Late keys mark `decryption`; DC's search marks consume it; one store, one key (1.20). | Element's separate index skipped UTDs and never revisited them. | `lateKeyMakesEventsSearchable` (IT; with DC) |
| C101 | Credentials and crypto split by updates, reinstalls or transfers | Same as C9 and C13; Keychain items move with Migration Assistant, so the host UUID binding, not the Keychain, detects transfers. | Element X detected mismatched transfers only on iOS. | `copiedStoreIsRetiredBeforeAnyOlmUse`, `swappedAccountStoreRefused` (ST) |

### 2.3 Major failure modes of EI's domains

| Domain report, mode | Fabric mechanism | Regression test |
|---------------------|------------------|-----------------|
| UTD 10: history unreadable on new devices; expected UTDs shown as errors | Typed reasons with expected ones rendered neutrally; resumable full restore and on-demand fetch; history bundles (1.20, 1.27, 1.30). | `newDeviceDecryptsHistoryFromBackupWithoutErrors` (IT; two Fabric devices, nio), `inviteeGetsSharedHistoryOnly` (IT; bundle driver) |
| UTD 7: late keys never re-decrypt everywhere | 1.20. | `lateKeyUpdatesTimelineSummaryThreadQuoteAndLedger` (IT), race variant: key and event in one batch in both orders, 100 iterations; `keyImportedBetweenPrepareAndCommitDecryptsInBatch` (IT; a backup fetch committed between a segment's prepare snapshot and its transaction) |
| UTD 14: withheld and verified-only bugs | `key_share` states, withheld notices once per (session, device), policy change re-shares or rotates, verification independent of policy (1.18). | `verifiedOnlyWithholdsThenSharesAfterToggle` (IT; nio receives `m.unverified`, then decrypts the next message), `verificationCompletesWithVerifiedOnlyOn` (IT) |
| UTD 11: decryption and to-device backlogs freeze the app | Persisted payloads, prioritised chunked jobs, request coalescing, key requests only when backup cannot help (1.20, 1.22). | `ToDeviceIngestInteropTests/requestBacklogDoesNotDelayRoomKey` (OT; 2,000 key requests, their 2,000 cancellations, one open request and vodozemac's room key in one batch: the key is stored by the same transaction, each request costs one keyed row and queues no work, one request stays open) |
| UTD 12: wrong decryption context for threads, edits, redactions | Typed container `RoomId`; bundled and thread events through the same pipeline; redacted events never decrypted and their plaintext deleted (1.20). | `threadEditRedactionDecryptFromSyncRelationsAndContext` (IT; proxy strips `room_id` from bundled events) |
| UTD 13: strict or lossy parsing | Raw-byte signatures; lenient optional fields; canonical JSON property test (1.3, 1.4). | `canonicalJsonMatchesPythonOn10000Objects` (CT), `emojiZwjRtlPlaintextByteIdentical` (OT; nio) |
| UTD 9: remote-server failures in claim or query | `ClaimResult.transientFailure`, per-server breakers, `failing` users with backoff (1.14, 1.15). | `claimFailuresRetriedAndDecrypted` (IT; proxy returns `failures` three times) |
| UTD 15: UTDs undiagnosable | Correlation IDs inside to-device content, hashed session IDs at every hop, stored reasons and the "why" panel (1.32). | `utdTraceableAcrossSenderAndReceiverLogs` (ST; log export of both devices) |
| UTD 8: sync switches and resets drop to-device and device-list state | One acknowledging stream (backbone 2.6); `continuity == .initial` marks all lists dirty (1.14). | `discardedSyncTokenRequeriesAllTrackedUsers` (IT) |
| Verification 5: trust shields wrong or stale | Read-time `TrustGraph`; no stored shields; provenance upgrades (1.21, 1.23). | `verifyingPeerUpdatesOldMessageDecorationsWithoutReload` (IT; nio + SAS) |
| Verification 4: fragile protocol state machine | Pure total transition function with the table of 1.24. | `verificationTransitionTableAllPermutations` (ET; property test over event orders and duplicates), `simultaneousStartsComplete` (OT; nio) |
| Verification 6: prompts from incomplete state | `OwnIdentityState.loading` until own keys and 4S data are loaded; options computed together (1.23). | `freshRegistrationBootstrapsSilentlyNoPrompt`, `delayedKeysQueryShowsLoadingThenAllOptions` (IT; proxy delays 10 s) |
| Verification 10: cross-client interoperability | Advertise exactly the implemented methods; legacy MAC for nio; tolerate duplicated and reordered events (1.24). | `nioSasAsInitiatorAndResponderWithDuplicatedEvents` (OT) |
| Verification 13: silent no-op and destructive secondary flows | Typed terminal for every action; withdrawing verification asks for confirmation naming what is lost (E7). | `everySecurityActionReachesTypedTerminalUnderInjectedFailures` (IT) |
| Verification 7: identity changes not live | Pins and immediate own-identity change (1.23). | `peerIdentityResetIsShownAtTheNextSyncOverTheRelay`, `ownResetOnDeviceAShownOnDeviceBImmediately` (IT) |
| Verification 9: verification depends on fragile transports | To-device for own devices; DM confirmed in state before in-room requests; policy never applies (1.24). | `verifyUserWithoutDmWaitsForInvite` (IT; proxy delays invite 3 s) |
| Verification 11: server-side cross-signing quirks | Read-back after every trust upload; device IDs never supplied at legacy login; keys uploaded on every login path (1.9, 1.24, 1.28). | `signatureStrippedFromQueryReportsMismatch` (IT; proxy), `keysUploadedOnEveryLoginPath` (IT; password, SSO, OAuth) |
| Verification 8: device-list query storms | 1.14. | `failingRemoteUserQueriedBoundedTimesWhenIdle` (IT) |
| Backup 8: recovery keys rejected, prompts loop | `RecoveryValidation` with `notLoaded`; codec tested against vectors (1.25). | `recoveryKeyVariantsAccepted` (CT; spaces, newlines), `passphraseWith500kIterationsUnlocks`, `accountDataDelayedValidationWaits` (IT) |
| Backup 4: restore all-or-nothing | Resumable per-room restore, on-demand preemption, triggered on every key path (1.27). | `restoreResumesFromCheckpointAfterKill`, `ratchetedPastIndexFetchesEarlierCopy` (IT) |
| Backup 9: recovery and backup operations fail silently | Typed results with deadlines (E7). | `backupFlowsShowTypedErrorsUnderInjectedFailures` (IT; 500 on version, 403 on account data, hang on keys PUT) |
| Backup 10: merge and provenance wrong | 1.21. | `lowerIndexFromBackupThenDirectKeyEndsAuthenticated`, `worseImportChangesNothing` (ET) |
| Backup 6: backup trust fails silently | `BackupTrust` with ignored unknown signatures, key-match signature addition, visible verdict (1.27). | `deletedDeviceSignedBackupUntrustedMasterSignedTrustedKeyMatchedSigned` (IT; driver) |
| Backup 7: keys never reach the backup | `backed_up_gen` for every source including the agent; auto-enable honouring `m.key_backup`; pending count observable (1.27). | `allSessionsReachBackupIncludingAgentOnly` (ST; 100 messages, half while only the agent runs; vodozemac downloads and decrypts them) |
| Backup 12: logout, password change, key loss | Keys-at-risk count before logout; secret storage and backup independent of the password (1.11). | `logoutShowsAtRiskCountWhileUploadsBlocked`, `passwordChangeKeepsBackupDecryptable` (IT) |
| Backup 5: imports from other implementations fail as a batch | Per-session outcomes, lenient non-security fields (1.27). | `malformedBackupSessionsImportedOrRejectedLikeVodozemac` (OT; 100 sessions, 3 malformed) |
| Backup 11: dehydrated devices | Not in v1.19; Fabric implements none. A dehydrated device of the user appears as an ordinary listed device, and no EI flow depends on it. | covered by device-list tests |
| Backup 13: manual export and import | Streaming in the spec format (1.31). | `keyExportsCrossBetweenFabricAndNioAndEachSideDecryptsTheSameMessages` (OT; 120 Fabric and 240 nio sessions, and the messages each side decrypts), `exportWritesEveryPageToTheFileAndReadsEachInTheSameStepsAtTenTimesTheSessions`, `importOfANioShapedFileHoldsTheSamePeaksAndMergesEveryBatchInTheSameStepsAtTenTimesTheSessions` (IT; pages, steps and held amounts equal at 6 and 60 sessions) |
| Multi-process 10: SQLite contention | Backbone (one writer, fenced; chunked jobs). | BB-A1, `uploadDoesNotDelaySends` |
| Multi-process 13: agent effects invisible to the app | Everything the agent learns is committed (keys, decrypted events, verification requests, outbox) and published by the cross-process watcher (backbone 2.5). | `agentOnlyKeyVerificationAndReplyAreVisibleInAHeldAppMember` (ST) |
| Multi-process 12: one undecodable stored value | Open enums, raw bytes, per-row codec version; `corruptRow` isolates one row. | `unknownAlgorithmAndCodecVersionIsolatedPerRow` (ET) |
| Multi-process 14: agent leaks | No EI caches beyond the bounded ratchet cache (64 entries in the agent). | the agent's resource census over simulated hours and handovers (PN-S28, PN-S28c; owed by run-17 S-IDLE-RESIDUE), with its footprint as PN-S28b's report |
| Security 6, 8, 9, 4, 11 (rendering spoofing, URL previews, third-party connections, OS stores, receipts) | Owned by ES, PN and DC. EI supplies sender authenticity (1.23), the sticky encryption state through DC for the preview rule, and sealed decrypted payloads. | owners' tests |
| Auth A6: OAuth fragility | Spec OAuth with persisted metadata, PKCE, single-use `state`, no local-clock validation (1.9). | `oauthLoginWithClockSkewAndDuplicateCallback` (IT; tuwunel native OIDC; the answers' `Date` from the listener's virtual clock, moved 2 h ahead between two sign-ins on unmoved clocks: the issue instants differ by exactly 7,200 s) |
| Auth A5: soft logout broken | Same-device re-auth with continuity check; crypto reused (1.11). | `softLogoutReauthKeepsDeviceKeysAndHistory` (IT; tuwunel `access_token_ttl`, `refresh_token_ttl`) |
| Auth A9: discovery failures | Typed per-step errors, 30 s cancellable timeouts, `.well-known` optional (1.9). | `discoveryWithAndWithoutWellKnownAndSlowVersions` (IT; proxy; `/versions` held at the listener while the test clocks move to 1 ms before the request's own 30 s first-byte deadline, then released) |
| Auth A7: post-login setup incomplete | Persisted bootstrap checklist re-evaluated on every launch (1.12). | `firstKeysUpload500ThenKilledStillUploads` (IT; test clocks, no time limit: the failed attempt commits exactly once and the killed engine's one `work.intent.retryTimer` waits the kind's attempt-1 backoff; a retry delay lives only in that engine's memory, so the next owner sends the same bytes at once with the clocks unmoved) |
| Auth A8: logout incomplete | Journal plus runtime teardown (1.11). | `logoutWhileServerDownCompletesLocallyThenServer` (ST) |
| Auth A10: UIA dead ends | One resumable UIA engine with fallback and `m.oauth` (1.9). | `crossSigningResetKilledAfterUia401ResumesToCompletion` (IT) |
| Auth A12: requests bypassing the central client | EI issues every request, including discovery and token endpoints, through `RequestSender`. | ES's egress test |
| Auth A11: tokens leak | Backbone 7.3. | BB-A17 |

---

## 3. Spec coverage

### 3.1 Client-Server OpenAPI files

Files owned or used by EI. "EI" means EI implements the client side of every
operation through `RequestSender` (endpoint definitions are ES's, backbone
1.1); "uses" means another subsystem owns the operation and EI depends on it.

| File | Operations | Component |
|------|-----------|-----------|
| `keys.yaml` | `uploadKeys`, `queryKeys`, `claimKeys`, `getKeysChanges` | EI: `KeyMaintenance` (1.13), `DeviceTracker` (1.14, `getKeysChanges` narrows the dirty set when DC re-syncs from an older stored token instead of marking every user), `OlmSessionManager` (1.15) |
| `cross_signing.yaml` | `uploadCrossSigningKeys`, `uploadCrossSigningSignatures` | EI: `IdentityOperations` (1.28), `VerificationMachine` (1.24) |
| `key_backup.yaml` | `postRoomKeysVersion`, `getRoomKeysVersionCurrent`, `getRoomKeysVersion`, `putRoomKeysVersion`, `deleteRoomKeysVersion`, `putRoomKeyBySessionId`, `getRoomKeyBySessionId`, `deleteRoomKeyBySessionId`, `putRoomKeysByRoomId`, `getRoomKeysByRoomId`, `deleteRoomKeysByRoomId`, `putRoomKeys`, `getRoomKeys`, `deleteRoomKeys` | EI: `KeyBackup` (1.27). Single-session and per-room GET for fetch and restore; bulk `putRoomKeys` for upload; `getRoomKeysVersionCurrent` for version reads and the version create, update and delete for the identity operations (1.28). No production path sends `getRoomKeysVersion`, `getRoomKeys` or the per-session, per-room and bulk DELETE and per-session and per-room PUT variants (the repairs of `backupKeyMismatchesBackupVersion` are adopting the key or `resetBackup`, which deletes whole versions): their typed endpoints are exercised against tuwunel by `keyBackupBehavesAgainstTuwunel` (ES 4.1). |
| `to_device.yaml` | `sendToDevice` | EI: `e2ee.sendToDevice` (1.15) |
| `device_management.yaml` | `getDevices`, `getDevice`, `updateDevice`, `deleteDevice`, `deleteDevices` | EI: `AccountManagement` (UIA for deletion); a rename is read back with `getDevice` (`DeviceSessions.readBack`); on a server that supports the OAuth 2.0 API list and rename stay native, deletion is never sent and another device's sign-out deep-links the first listed of `org.matrix.device_delete`, `org.matrix.device_view` and `org.matrix.devices_list` (`AccountManagementPolicy.deviceSignOut`, CR-W11-28) |
| `login.yaml` | `getLoginFlows`, `login` | EI: `LoginFlows` (password, `m.login.token`, soft-logout re-login) |
| `login_token.yaml` | `generateLoginToken` | EI: `LoginFlows` (UIA, gated by `m.get_login_token`) |
| `logout.yaml` | `logout`, `logout_all` | EI: logout journal (1.11); `logout_all` offered in account settings with consent (`account.logoutAll` through `AccountDeparture`, composed by FabricAppRole's `AccountSecuritySettings`, 1.34), never on a server that supports the OAuth 2.0 API (CR-W14-25); never for a guest, whose journal sends no `/logout` and at most leaves its rooms (1.11, 1.36) |
| `refresh.yaml` | `refresh` | EI: `TokenRefresher` (1.10) |
| `registration.yaml` | `register`, `requestTokenToRegisterEmail`, `requestTokenToRegisterMSISDN`, `checkUsernameAvailability` | EI: `LoginFlows` registration (`m.login.msisdn` natively through `requestTokenToRegisterMSISDN` and the `submit_url`; its fallback page when the server refuses the medium or the `submit_url` is malformed or names a host outside the homeserver, its declared identity server and its issuer, `http` only to the local insecure homeserver itself (`ValidationHosts`); a number in use or denied asks for a number again, 1.9); guest registration (`kind=guest`) and the guest upgrade (`guest_access_token`, `GuestUpgrade`, 1.36) |
| `registration_tokens.yaml` | `registrationTokenValidity` | EI: `LoginFlows` |
| `whoami.yaml` | `getTokenOwner` | EI: OAuth user ID, definitive-logout confirmation (1.10); `is_guest` before a guest upgrade (only `true` lets it start), after it and in its recovery, where a missing field means a full account as the schema says (1.36) |
| `oauth_server_metadata.yaml` | `getAuthMetadata` | EI: `LoginFlows` OAuth (persisted) |
| `sso_login_redirect.yaml` | `redirectToSSO`, `redirectToIdP` | EI: `LoginFlows` legacy SSO via `WebAuthenticator` |
| `wellknown.yaml`, `versions.yaml` | `getWellknown`, `getVersions` | EI: discovery at login. Runtime capability refresh is ES's. |
| `account_deactivation.yaml` | `deactivateAccount` | EI: `AccountManagement`; followed by the logout journal (`AccountDeparture`, composed by FabricAppRole's `AccountSecuritySettings`, 1.34); `erase` only from v1.10; `id_server_unbind_result` reaches the outcome; on a server that supports the OAuth 2.0 API never sent: the account page's `org.matrix.account_deactivate` link when listed (CR-W11-28) |
| `password_management.yaml` | `changePassword`, `requestTokenToResetPasswordEmail`, `requestTokenToResetPasswordMSISDN` | EI: `AccountManagement` (UIA); `logout_devices` false by default; composed by FabricAppRole's `AccountSecuritySettings` (complexity checked first, `m.change_password`, the OAuth account page, CR-W11-28) |
| `administrative_contact.yaml` | `getAccount3PIDs`, `post3PIDs` (deprecated, not called), `add3PID`, `bind3PID`, `delete3pidFromAccount`, `unbind3pidFromAccount`, `requestTokenTo3PIDEmail`, `requestTokenTo3PIDMSISDN` | EI: `AccountManagement` (UIA where required); `bind3PID` takes `id_server` and `id_access_token` from the identity session (1.37); composed by FabricAppRole's `ContactSettings` (list, add by code or link, remove with `id_server` and its unbind result, find-me binding; `m.3pid_changes`, the OAuth account page, CR-W11-28) |
| `capabilities.yaml` | `getCapabilities` | uses (ES's stored facts): `m.change_password`, `m.3pid_changes`, `m.profile_fields`, `m.set_displayname`, `m.set_avatar_url` and `m.account_moderation` gate EI's account actions through `AccountManagementPolicy` (1.34); `m.get_login_token` is decoded into the facts but not read as built |
| `account-data.yaml` | `setAccountData`, `getAccountData` (global) | uses (DC's shared-document editor): `m.secret_storage.*`, `m.cross_signing.*`, `m.megolm_backup.v1`, `m.key_backup`, `app.fabric.rollback_marker.<device_id>` |
| `sync.yaml` | `sync` | uses (DC): `to_device`, `device_lists`, `device_one_time_keys_count`, `device_unused_fallback_key_types` feed `CryptoIngest` |
| `room_send.yaml`, `room_state.yaml` | `sendMessage`, `getRoomStateWithKey` | uses (DC): encrypted sends from `EncryptionService`; `m.room.encryption` fetch for `awaitState` |
| `content-repo.yaml`, `authed-content-repo.yaml` | `createContent`, `uploadContent`, `uploadContentToMXC`, `getContentAuthed`, ... | uses (DC upload steps, ES downloads): encrypted attachments and key bundles through `AttachmentCipher` |
| `inviting.yaml`, `create_room.yaml`, `joining.yaml` | `inviteUser`, `createRoom`, `joinRoom` | uses (DC): `e2ee.shareHistory` dependency before invites; encrypted DMs created with `m.room.encryption` in `initial_state` |
| `openid.yaml` | `requestOpenIdToken` | the identity session's registration at the identity server (1.37) |

### 3.2 Modules and other spec parts

| Spec part | Component |
|-----------|-----------|
| `modules/end_to_end_encryption.md`: recommended client behaviour | `SharingPolicy` default and trust display (1.18, 1.23); cross-signing bootstrap (1.28); identity-change alerts (1.23) |
| key distribution, algorithms, device keys, one-time and fallback keys, uploading keys | 1.3, 1.13 |
| tracking the device list for a user (incl. the concurrent-query warning) | 1.14 |
| sending encrypted attachments | 1.29 |
| device verification, key verification framework | 1.24 |
| SAS (MAC, HKDF, decimal, emoji, error handling) | 1.3, 1.24 |
| cross-signing (incl. key and signature security) | 1.14, 1.23, 1.24, 1.28 |
| QR codes | 1.3, 1.24 |
| key requests | 1.22 |
| server-side key backups (decryption key, algorithm, `m.key_backup` preference) | 1.27 |
| key exports | 1.31 |
| sharing keys between users (shareable sessions, bundle construction and receipt) | 1.21, 1.30 |
| `m.olm.v1.curve25519-aes-sha2` (validation, sender verification, recovery from undecryptable messages) | 1.3, 1.15, 1.16 |
| `m.megolm.v1.aes-sha2` (replay, sender checks, session updates, rotation) | 1.3, 1.19, 1.20, 1.21 |
| protocol definitions: `m.room.encryption`, `m.room.encrypted`, `m.room_key`, `m.room_key_request`, `m.forwarded_room_key`, `m.dummy`, key management API, extensions to `/sync` | 1.4, 1.16 |
| reporting that keys are withheld | 1.18, 1.20 |
| `modules/secrets.md` (storage, key storage, `aes-hmac-sha2`, key representation, passphrases, sharing, `m.secret.request`, `m.secret.send`) | 1.25, 1.24 |
| `modules/send_to_device.md` | 1.15, 1.16 |
| `modules/device_management.md` | `AccountManagement` |
| `identity-service-api.md` (authentication, terms of service, association lookup, establishing associations), `data/api/identity` (`v2_auth`, `v2_terms`, `v2_ping`, `v2_lookup`, `v2_email_associations`, `v2_phone_associations`) | 1.37 (session, selection, terms, lookup, validation and bind); the wire is ES 1.2.8 |
| client-server-api "Identity server account data" (`m.identity_server`), `m.accepted_terms` | 1.37 (`IdentityServerSelection`; written through DC 13.3) |
| `modules/openid.md` | 1.37: identity-server registration is the token's consumer |
| `modules/guest_access.md` (guest registration, the client behaviour list, upgrade) | 1.36: guest accounts stored with their access on servers that advertise v1.2 or later, the guest profile, the local gate (1.7), no key requests sent or answered (1.22), SAS verification of other people's devices with its pins signed after an upgrade (1.24), membership changes of others through the listed state write (S12, DC 9.10), the upgrade journal, leaving the rooms at removal (1.11); the request rule is ES 1.3.7 |
| `modules/sso_login.md` | 1.9 |
| `modules/history_visibility.md` (as input to `shared_history` and recipients) | 1.17, 1.19, 1.30 |
| `modules/account_data.md` (secret-storage and backup documents) | 1.25, 1.27 |
| `modules/dm.md`, `modules/room_upgrades.md` (encryption carried in `initial_state`) | requirement on DC (section 5.2) |
| `modules/voip_events.md` (call events encrypted in encrypted rooms) | 1.17 via DC sends |
| `_index.md` client authentication: API discovery, registration, login, access tokens, devices, refreshing, soft logout, account management, UIA (all stage types, fallback, identifier types), legacy login, OAuth 2.0 aware clients, OAuth 2.0 API (flows, metadata, client registration, scopes, grants, revocation, user registration, account-management URLs), account locking and suspension | 1.9, 1.10, 1.11, `AccountManagement` |
| `_index.md` forming relationships (cleartext `m.relates_to`) | 1.17, 1.20 |
| `content/olm-megolm/olm.md`, `megolm.md` | 1.3 |
| appendices: canonical JSON, signing JSON, unpadded Base64, cryptographic key representation, identifier grammar | 1.3, 1.25, FabricJSON (DC) |
| dehydrated devices, MatrixRTC keys | not in v1.19 (no occurrences in `content/` or `data/`); not implemented |

---

## 4. Test strategy

### 4.1 Oracle levels

No Element-made software is used in any test (REQUIREMENTS, owner
decisions). Every EI test states its level in its documentation comment.

| Level | Oracle | What a pass proves | Limits |
|-------|--------|--------------------|--------|
| L1 | A third-party counterpart: tuwunel (server semantics, signature verification on `/keys/signatures/upload`, UIA, refresh-token rotation and reuse revocation, backup storage, OAuth provider) and matrix-nio (Olm, Megolm, to-device, key requests and forwarding, `m.dummy`, legacy SAS, key export, attachments) | Fabric interoperates with an implementation it did not write. | nio lacks cross-signing, request/ready, QR, backup, secret storage, withheld, fallback keys, bundles (N1). |
| L2 | vodozemac 0.10 primitives driven directly from Python: `Account`, `Session`, `GroupSession`, `InboundGroupSession`, `Sas`/`EstablishedSas`, `PkEncryption`/`PkDecryption`, Ed25519 verification | Fabric's protocol bytes and its accept/reject decisions match an audited implementation, case by case. | Protocol flows above the primitives are not checked. |
| L3 (weaker oracle) | Python drivers composed by EI from the spec text, using vodozemac primitives plus pycryptodome and pyca/cryptography (already installed as nio's and aiortc's dependencies) | Fabric agrees with an independent composition of the spec for cross-signing, request/ready and in-room verification, QR, secret storage, secret sharing, backup trust and configuration, withheld notices, history bundles, rollback markers. | The drivers are Fabric's own reading of the spec, so a shared misreading can pass. Drivers live in `FabricTestHarness/Peers/EI/`, are written against the spec without access to the Swift implementation's tests, and are reviewed separately. |
| L4 (weakest) | Static vectors: RFC 5869, RFC 7748, RFC 8032, NIST SP 800-38A, the spec's QR example bytes, SAS decimal bit layout, recovery-key encoding, canonical JSON examples | Arithmetic and encodings are right. | Says nothing about protocol use. |

### 4.2 Component oracle matrix

| Component | L1 | L2 | L3 | L4 | Representative tests |
|-----------|----|----|----|----|----------------------|
| Primitives | tuwunel signature checks | Ed25519, X25519 edge keys | AES, PBKDF2, HKDF via pycryptodome | RFC and NIST vectors | `lowOrderAndZeroKeysRejectedLikeVodozemac`, `hkdfMatchesRfc5869` |
| Olm | nio to-device | `Session` both directions, limits V1, V2, V8, replay V3, pre-key V9 | Olm message parser for duplicate (ratchet key, chain index) detection | | `olmLimitsMatchVodozemac`, `killAfterOlmAdvanceResendsIdenticalCiphertext` |
| Megolm | nio rooms | `GroupSession`, `InboundGroupSession`, `export_at` | | | `megolmExportImportAgreeWithVodozemac`, `replayedEventShownOnceNeverFlagged` |
| One-time and fallback keys | tuwunel claims (T1, T2), nio establishing sessions | `Account` fallback semantics | | | `exhaustingOneTimeKeysThenFallbackStillDecrypts`, `omittedOtkCountTriggersOneConfirmationNotAStorm` |
| Device lists | tuwunel `device_lists`, nio adding devices | | | | `newPeerDeviceWhileStoppedReceivesKeysAfterInitialSync` |
| Key distribution, withheld | nio decrypts after shares | | withheld receipt by the driver | | `roomEventFollowsSuccessfulToDevicePut`, `verifiedOnlyWithholdsThenSharesAfterToggle` |
| Decryption, UTD index, late keys | nio, tuwunel | | | | `lateKeyUpdatesTimelineSummaryThreadQuoteAndLedger` |
| Key requests and forwarding | nio requests and forwards | | unsolicited forward from another user | | `unsolicitedForwardedKeyIgnored` |
| Cross-signing, trust | tuwunel `device_signing` and `signatures` (T4) | Ed25519 | `xsign_driver.py` | | `uncrossSignedDeviceOfVerifiedUserWithheld`, `peerIdentityResetIsShownAtTheNextSyncOverTheRelay` |
| Verification | nio legacy to-device SAS | `Sas`, `calculate_mac`, `calculate_mac_invalid_base64` | `verify_driver.py` (request/ready, in-room, crafted mismatches; no QR commands yet, CR-W7-23) | QR example, decimal layout; QR codes of other clients built byte by byte from the spec in the machine tests (modes 0x00 to 0x02, wrong keys, wrong secret) | `nioSasAsInitiatorAndResponderWithDuplicatedEvents`, `macNamingAKeyOutsideTheStartCancelsWithKeyMismatchOverTheRelay`, `qrMode01OwnDeviceTrustingMasterVerifiesBothWays` |
| Secret storage and recovery | tuwunel account data | | `ssss_driver.py`, `checker.py` | recovery-key encoding | `eachInconsistentConfigurationReportsVerdictAndRepairs` |
| Key backup | tuwunel backup endpoints | `PkEncryption`/`PkDecryption` | `backup_driver.py` (signatures, malformed sessions) | | `simultaneousBackupEnableYieldsOneVersion`, `malformedBackupSessionsImportedOrRejectedLikeVodozemac` |
| Identity operations | tuwunel UIA and MSC3967 | | `checker.py` | | `identityResetConvergesOnTuwunelAfterAHaltAtStepNineOrCompensationStepTwo` (two steps killed by a scoped `halt`; every step in process: `resetIdentityEndsAsTheJournalSaysAfterAHaltAtEveryStepOnTheKeyServer`) |
| Attachments | nio `encrypt_attachment`/`decrypt_attachment` | | | | `attachmentsInteropBothDirections`, `tamperedAttachmentNeverExposed` |
| History sharing | tuwunel media and to-device | Megolm export | `bundle_driver.py` | | `inviteeGetsSharedHistoryOnly` |
| Key export | nio `export_keys`/`import_keys` | | | | `keyExportsCrossBetweenFabricAndNioAndEachSideDecryptsTheSameMessages` |
| Credentials, refresh, soft logout | tuwunel rotation, grace, revocation, TTLs (T3) | | | | `concurrent401sProduceExactlyOneRefresh`, `softLogoutReauthKeepsDeviceKeysAndHistory` |
| Login, OAuth, UIA | tuwunel password, registration token, native OIDC (reserved-port mode, test browser), UIA | | | | `oauthLoginWithClockSkewAndDuplicateCallback`, `crossSigningResetKilledAfterUia401ResumesToCompletion` |
| Keychain custody, binding | none possible (OS behaviour) | | | | Keychain double in AT; opt-in keychain suite against the login keychain with `app.fabric.test.<uuid>` services, deleted on teardown, whose writes run in the signed bundle launched through LaunchServices (`open -n -W build/Fabric.app --args --self-test keychain <case>`), never from a shell-launched test process (K13); PN-P5 and `headlessRoleUpdatesAppKeychainItemSilently` in wave 0 (PLAN W0.7) |
| Rollback and copy detection | tuwunel account data | | | | `restoredStoreAndKeychainDetectedByServerMarker` |

### 4.3 Fault injection and system tests

| Fault | How | Used by |
|-------|-----|---------|
| Kill at EI crash points | In process (docs/TESTING.md rule 5): a `CrashScope` halts the test's crash world at each debug `CrashPoint` (backbone), and `CrashMatrix` kills at every boundary its dry runs list, once and again in recovery (C10's `CryptoEffectsCrashMatrixTests`); no EI test kills a process: `afterToDevice(k)`, `afterOlmSuccessorBeforeCommit`, `afterShareCommitBeforePut`, `afterToDevicePutBeforeRecord`, `afterMegolmEncryptCommit`, `afterKeyBatchGenerated`, `afterKeyUploadPutBeforeRecord`, `afterRefreshMarkedInFlight`, `afterTokenResponseBeforeCommit`, `afterWatermarkCommitBeforeMirror`, `afterBootChangeCommit`, `afterPrepareSharesBeforeEncrypt`, `afterIdentityStep(k)`, `afterCompensationStep(k)`, `afterBackupChunkPutBeforeRecord`, `afterLogoutStep(step)` | C10, C13, C36, C37, C39, C40, C57, C66, C67, C72 rows |
| Account-lifecycle kills | In-process crash worlds (docs/TESTING.md rule 5): the production `ProcessRuntime` over one data root, killed by a `halt` rule at the guest upgrade's journal points, the creation's points, `logout.afterSealingKeyDeleted`, `carryHeld.afterRead`, `salvage.beforeCommit(k)` and the refresh's `inFlight` points, with the Keychain, `ServerModel` and clock shared across incarnations; a debug-only `AccountRegistry.observeCommits` observer judges every registry commit (no two ownable rows of a user, no member row whose store holds a guest token). Each upgrade point is relaunched as the app alone and with the agent owning the guest first; a member end of an another-device run lists the keyless new device under Other sessions. A committed creation whose store cannot be read stays `creating` until it can; a guest's removal resolves its replacing row first; a guest token rejected during the upgrade's exchange interrupts and never retires before the attempt ends. `AccountLifecycleCrashMatrixTests` (FabricIntegrationTests), with the salvage job's own counts in `SalvageRetiredJobTests`, CR-W13-103 | C9, C29, C58, 1.9, 1.10, 1.11, 1.36 |
| Handovers | `HostPair` over a `HostRig` (ES 1.13.8), on the rig's manual clocks with no forced yield on a real timer: the owner is parked at an enumerated point and the account changes hands there by a yield, by a failure with abandon or by a quit. PN-S3's `handoverAtEveryPipelinePointLosesAndDuplicatesNothing` (`HandoverNotificationSystemTests`: 5 sync-batch and 4 reconciler-pass points by the 3 kinds, 27 cases) and `ownerDyingInItsLastPassLeavesOneNotificationPerMessage` (the owner dies at `notify.midLastPass` in the last pass of a yield or of a quit, 2 cases); C8 and C41's `handoverAtEverySendPointNeverReusesAnIndexOrChain` (`IndexReuseSystemTests`: 3 key-share and 2 send points by the 3 kinds, 15 cases); BB-A7's `newOwnerDecryptsARotatedRoomKeyWhereverItArrivesAroundAYield` (`RotatedKeyHandoverSystemTests`: the rotated room key's 4 arrivals around a yield); `handoverAfterAStatePartOfAJoinLeavesTheSuccessorHoldingEveryMember` (`SegmentedJoinHandoverSystemTests`: `sync.afterStatePart` by the 3 kinds); BB-A6's `handoversKeepAtMostOneSyncInFlight` (`SyncExclusivitySystemTests`: a yield, a quit, a yield, a death and an agent restart in turn, twice over). Apart from these, C14's `agentReceivedOlmSessionUsedByAppAfterHandover` (`HandoverCryptoSystemTests`), a handover across a real process boundary, runs on a `ProcessRig` (ES 1.13.8) | C3, C8, C14, C41 |
| Keychain behaviour | `KeychainDouble` in FabricTestDoubles (EI folder): per call `present`, `absent`, each OSStatus class, a blocking call that never returns, a value overwritten by a foreign writer. The unit fixtures' copy (FabricAccountTests `Support/`) counts its calls with awaitable waits (`waitForReads(atLeast:)`, `waitForUpdates(atLeast:)`), and the custodian over it measures its deadlines on a manual Keychain clock of the fixture's own that only a deadline test advances, by exactly the 50 ms launch or 2 s background bound, so every other call ends with the double's answer (CR-W13-49) | C6, C29, C56, C99 |
| Host identity | `HostIdentityDouble` returning another host UUID or another boot session | C13, C101, gate and rotation tests |
| Clocks | `TestTimeSource` jumps ±2 h; server-time advance through crafted `origin_server_ts` | Law 14, fallback retention, revalidation, rotation by time |
| Fault proxy rules (DC's proxy, EI rules, on the test's own listener; the `ServerFace` quirk cases of DC 6.10 where a test's path depends on what a face changes) | strip `device_one_time_keys_count`; strip `device_lists.changed`; strip `m.room.encryption` from sync and `/state`; drop the response of `sendToDevice`, `keys/signatures/upload`, `refresh`, `keys/upload`; 500 bursts; hold syncs carrying `m.room_key`; duplicate a sync response; rewrite a device's keys in `/keys/query`; add `failures`; answer `M_WRONG_ROOM_KEYS_VERSION` once; delay invites; flip a byte of downloaded media | most IT rows |
| tuwunel configs | `refresh_token_ttl`, `refresh_token_reuse_grace` 0 and 15, `refresh_token_reuse_revoke`, `refresh_token_hard_logout` true and false, `one_time_key_limit = 60`, native OIDC with `well_known.client`, UIA password (`ServerConfiguration`, ES 1.13.1). No test waits for a tuwunel lifetime: a token's expiry is the listener's (`FaultProxy.expireAccessToken`, `expireRefreshToken`, on its virtual clock, ES 1.13.3), and tuwunel's own lifetimes are set beyond any process's | C57, C58, A5, T2 pruning, OAuth |
| Disk full and storage faults | BB-A10 with an encrypted workload | C15, C59 |
| Locale | BB-A18 locales for recovery input and login | Law 24 |

### 4.4 Harness additions (EI owner folder)

| File | Commands |
|------|----------|
| `Peers/EI/nio_e2ee.py` | `login` (after raw two-step UIA registration, since nio's `register_with_token` fails on tuwunel), explicit `keys_upload`, `keys_query`, `keys_claim` after each sync (nio's plain sync does not), `send_encrypted`, `await_decrypted`, `request_key`, `export_keys`, `import_keys`, `sas_start`, `sas_accept`, `sas_confirm`, `encrypt_attachment`, `decrypt_attachment`, `claim_all_one_time_keys`, `delete_device`; FabricInteropTests' suites share one process of it, as of `ssss_driver.py` and `vodo_oracle.py`, per test process (`SharedOracles`, CR-W13-117) |
| `Peers/EI/vodo_oracle.py` | Olm and Megolm encrypt or decrypt on given state, accept/reject classification of given bytes, SAS bytes and MACs, `PkEncryption`/`PkDecryption`, Olm message field parsing for duplicate detection, account signatures (`account_sign`); the verification tests share one process per test process (`SasOracle`) as the other devices' SAS and Olm, and FabricInteropTests' suites share another (`SharedOracles`, CR-W13-117) |
| `ToDeviceRelay` (FabricIntegrationTests `Verification/Support/`) | the in-memory server of the verification logic tests (CR-W13-78): Fabric's `/sendToDevice` into an outbox the test reads, delivered events in the next `/sync`, `/keys/query` and `/keys/claim` from a directory the test publishes and Fabric's uploads fill, signature uploads stored, lost or refused as scripted, every request logged for exact counts; the other devices are `RelayDriver`s over the oracle |
| `Peers/EI/xsign_driver.py` | create cross-signing keys for a nio user (vodozemac accounts as signing keys), sign devices, reset identity, upload an unsigned device |
| `Peers/EI/verify_driver.py` | request/ready/start SAS flows per spec, crafted key IDs and keys, sending or withholding secrets; `ext_ei_verify.py` waits for an event by long-polling until it comes, with no deadline (CR-W13-78) (QR commands not built yet: the QR payload, scanning Fabric's code and `m.reciprocate.v1` with a chosen secret, CR-W7-23) |
| `Peers/EI/ssss_driver.py`, `backup_driver.py`, `bundle_driver.py`, `checker.py` | secret-storage configurations per verdict, passphrase keys, recovery-key encoding; backup versions with chosen signatures and malformed sessions; bundle send and receive (`ext_ei_bundle_await` syncs once after the sender's share was answered and takes the next bundle, failing at once when none came, with no deadline, CR-W13-117); independent consistency checker for identity, secret storage and backup |

### 4.5 Benchmarks (`FabricBench`, EI folder)

Built: `e2ee.megolmDecrypt500Events`, `e2ee.redecrypt200OnLateKey`, `e2ee.coldStartZeroDecryptions` and
`e2ee.fourHundredForwardedKeysDecryptAtMostTwoHundredInline`. They report 1.33's targets into the release report and
never fail on a time (CR-W13-26); each run still checks its functional counts (every event decrypted against the
snapshot, zero decryptions at a cold start, exactly 200 events decrypted inline and 200 sessions deferred to
`e2ee.redecrypt`), and a failed count fails the scenario. The same counts gate in the normal suites
(`DecryptionCountTests`, `SyncEngineKeyDeliveryTests`). The rest of 1.33's rows have no report yet ("none built" in
the table); each is protected by its count there. `fourHundredForwardedKeysDecryptAtMostTwoHundredInline` has no
target of its own: 1.33's 20 ms row covers its inline re-decryption, which `redecrypt200OnLateKey` measures alone;
merging its 400 session copies is covered by no 1.33 row (about 36 ms in total on the development Mac, about 19 ms of
it the merge).
`custodyMirrorWriteLatency` (one Keychain watermark write, p50 and p99) runs
in the opt-in keychain suite, because only the real login keychain gives a
meaningful number; its result is a report, never a gate.

---

## 5. Interfaces with other subsystems

### 5.1 Provided by EI

| Interface | Declared in | Consumer | Isolation | Shape |
|-----------|-------------|----------|-----------|-------|
| `CryptoIngest` (`applyToDevice`, `applyKeyMetadata`, `applyMembershipChanges`, `decryptRoomEvents`, `continuityLost`) | FabricE2EE | DC sync batch, steps 2, 3, 5; DC's continuity-loss transaction (DC 6.8) | inside the writer | 1.16 |
| `DecryptionService.preDecrypt`, `eventRedacted`, `eventsEvicted`, `eventsForgotten`, `decryptFetched` | FabricE2EE | DC prepare stage, redaction step, eviction and forgotten-room chunks, fetched-event settlement (pages, islands, fetch by ID; CR-W12-11) | `@concurrent`; writer | 1.20 |
| `VerificationFlowReader` (open requested flows with `expiresAt: ServerInstant`) | FabricE2EE | PN `verificationRequest` alert | readers | 1.24 |
| `EncryptionService` (`decide`, `prepareShares`, `encrypt`) and `SendPurpose`, `SharePreparation`, `PolicyOutcome`, `PolicyBlock` | FabricE2EE | DC room-send kind (text, media, reactions, edits, call events, verification) | inside transactions | 1.17, 1.18 |
| `DecryptedPayloadReader` | FabricE2EE | DC timeline, summaries, search; PN notification bodies | readers | `decrypted(event) -> DecryptedRead` with cases `.decrypted(DecryptedPayload, MessageAuthenticity)`, `.undecryptable(UndecryptableReason)`, `.notEncrypted`, `.redacted` |
| `TrustReader` (`MessageAuthenticity`, `UserIdentityState`, device trust, room shield inputs), `OwnIdentityState`, `ConfigurationVerdict`, verification flows | FabricE2EE | ES presentation | readers | 1.23 to 1.26 |
| `AttachmentCipher`, `AttachmentDecryptor` | FabricCrypto | DC upload steps, ES FabricMedia | pure, streaming | 1.29 |
| `StoreCustody.check`, `CustodyVerdict` | FabricAccount | PN ownership coordinator and runtime (before reading with the key and before acquiring) | async | 1.7 |
| `IdentityGate` (`onAcquire(bootSession:in:)`) | FabricE2EE | PN ownership coordinator (first fenced transaction after acquisition; acts only on a boot-session change) | inside the writer | 1.7 |
| `CustodyMirror` (`ensure(atLeast:)`, lease-scoped, finished before the writer closes) | FabricAccount | PN ownership coordinator (construction and teardown); DC send kind and EI remote steps (transmit gate) | actor | 1.7 |
| `WipeLeaseProvider` (declared; PN's coordinator implements `acquireForWipe`) | FabricAccount | `RegistryJournalRunner` | async | 1.11 |
| `NotificationWiping` (declared; PN's runtime supplies the conformance over `NotificationWipe.removeDelivered(account:)`), so the logout journal, built before PN's poster, calls it without depending on FabricNotify | FabricAccount | `RegistryJournalRunner` (`wipingLocal`, under the wipe lease) | async | 1.11 |
| `CredentialSource` implementation, `refreshCredentials` command | FabricAccount | ES FabricNet; non-owner processes | actor | 1.10 |
| `SealingKeyProvider` implementation (`KeyCustodian`) | FabricAccount | DC FabricStore | actor plus thread | 1.6 |
| `AccountRegistry` (stages, access, `accountsChanged`) | FabricAccount | PN runtime, ES account UI | registry database | 1.8, 1.36 |
| `GuestUpgrade` (`GuestUpgradeOutcome`) | FabricAccount | ES upgrade sheet (ES 1.4.7) | actor, app only | 1.36 |
| `LoginFlows`, `UIAState` | FabricAccount | ES login and UIA UI through `WebAuthenticator` | actor, app only | 1.9 |
| Commands of 1.34 | FabricE2EE, FabricAccount | ES (UI), PN (notification actions) | inbox | 1.34 |

### 5.2 Required from other subsystems

From DC:

| # | Need | Why |
|---|------|-----|
| D1 | `RoomFactsSource`: `encryption(room) -> RoomEncryption` (sticky; `unencrypted(confirmedBy:)` only from a complete snapshot; `encrypted` with an open algorithm enum); `recipients(room) -> Knowledge<RecipientSet>` (joined, plus invited unless history visibility is `joined`, from a complete list, with Fabric's own membership changes applied immediately); `historyVisibility(room)`; `ownMembership(room)` with the inviter; `pendingStateRefresh(room)` (the live `sync.refreshRoomState` a lagging `state_after` left the room waiting for, DC 6.10); `membershipAt(event) -> Knowledge<MembershipAtEvent>` | 1.17, 1.20, 1.30 |
| D2 | `NormalizedBatch.issuedAtCommit: CommitSeq` and `NormalizedBatch.continuity: SyncContinuity` (`.incremental`, `.initial(previous: SyncToken?)`) | 1.13, 1.14 (section 7) |
| D3 | Inside each room savepoint of step 5, after state and timeline: `CryptoIngest.applyMembershipChanges` (joins, invites, leaves, kicks, bans, and every non-join membership of a `limited` batch) and `decryptRoomEvents` with the container `RoomId`; bundled and thread events extracted as separate encrypted refs. For a room applied in state parts: non-member state in the first part, and `applyMembershipChanges` once per part with that part's member events (1.14) | 1.14, 1.19, 1.20 |
| D4 | The redaction step calls `DecryptionService.eventRedacted` | 1.20, C90 |
| D4a | DC's eviction chunk calls `DecryptionService.eventsEvicted` in the same transaction for evicted encrypted events, so `decrypted_event` and `megolm_index_use` rows leave with them; EI's replay guard holds no `event_nid` | 1.20 |
| D5 | Room-send kind steps: await `EncryptionDecision`, own join and complete members; attach `SharePreparation.ready` dependencies; store `ShareWait`, `PolicyOutcome` and `PolicyBlock` on the outgoing item for the room and the room list; encrypt as a local step committing ciphertext and transaction ID; media steps commit `EncryptedFile` before upload | 1.17, 1.18, 1.29 |
| D6 | `GET /rooms/{id}/state/m.room.encryption/` for `awaitState`; DM creation and room upgrades put `m.room.encryption` in `initial_state` | C62, C86 |
| D7 | Invite intents depend (`mustAttemptFirst`) on `e2ee.shareHistory`, which DC's `MembershipHandler` creates in the invite's import transaction for a room it knows is encrypted, except a guest's, for which none is created (1.36) | 1.30 |
| D8 | Shared-document lane for global account data types `m.secret_storage.*`, `m.cross_signing.*`, `m.megolm_backup.v1`, `m.key_backup`, `app.fabric.rollback_marker.<device_id>`, with read-latest, write and read-back; merge rules for those documents in DC 13.3 with the typed patches of 1.25 and `advanceMarker`; a patch precondition that fails in `merge` ends the step with the typed outcome `preconditionFailed(latest)` returned to the calling EI kind (never parked); the editor's sub-steps usable inside EI's identity-operation kind with that kind's own `resumption`; a `Knowledge` that secret-storage account data is loaded | 1.25, 1.7, 1.23, 1.28 |
| D9 | Sealing codec with per-row associated data; schema modules `account` and `e2ee` registered; deferred jobs with `DrainPolicy` and priority ordering; `CommitContext.attention` readable by job chunks | 1.5, 1.20, 1.27 |
| D10 | `SecretBytes` zeroes its storage on deinit (best effort) | E10 |
| D11 | The post-commit `CommitObserver` of DC 15 on the owner's writer, so EI's `CustodyMirror` starts the Keychain watermark write right after a commit that advanced the watermark; `StoreIdentity` keeps carrying `commitSeq` for diagnostics only | 1.7 |
| D12 | Media send steps that use the staged ciphertext and the `EncryptedFile` from the command payload (DC 12.5): upload it as-is when the decision is `encrypt`, decrypt it into a temporary file for the upload when the decision is `plaintext`; no `encryptAttachment` step | 1.29 |
| D13 | `EncryptedEventSource` (declared in FabricE2EE's `DecryptionSources` with `EventMembershipSource`, which is D1's membership at an event, PN's `NotificationRelevance` and the key backup's `SessionBackupStatus`): the stored encrypted events among a set of `event_nid`s with their container room, read inside the writer transaction, so a late key and `e2ee.redecrypt` decrypt events of earlier transactions | 1.20 |
| D14 | In-room verification (1.24): `VerificationRoomTransport` implemented by DC's `VerificationRoomSends` (the request into the user's direct chat, creating it through `sync.openDM` when there is none, and every flow event on the room's verification lane, encrypted with `SendPurpose.verification(peer:)`; the request's event ID handed to `recordInRoomRequest` in the send's recording transaction; `ownRequest(to:in:)` answering from the room's send rows whether a request of this device to that user is queued or in flight with its event ID not recorded, the only case in which an in-room event of an unknown flow is kept, CR-W7-24); inside each room savepoint of a stream response, after decryption, every event the merge placed in main that is an `m.room.message` request or an `m.key.verification.*` event (decrypted, with the envelope's cleartext `m.relates_to`) handed in timeline order to `receiveInRoom`; a verification send's definitive failure handed back through `SendRoomEventKind.failing` (`VerificationLaneFailures`): `report(.sendFailed(reason), to: flow)` for a flow event, with the flow's later queued events discarded, `recordUnsentInRoomRequest(to:chat:reason:)` for a request (`chat: .room(room)`), and a `sync.openDM` for a request that fails for good handed back through `OpenDMKind.failing` (`chat: .notCreated` before the room exists) | 1.24, CR-W7-9, CR-W7-10 |
| D15 | The guest profile's DC parts (DC 9.10): receipts, the fully-read marker and the marked-unread flag held locally, held direct acceptances, no `m.recent_emoji` record, joins through `POST /rooms/{roomId}/join`, invites, removals, bans and unbans through `PUT /rooms/{roomId}/state/m.room.member/{userId}` with no `e2ee.shareHistory` dependency, redaction through `PUT /send`, absent rooms settled from the own member state, thread gaps filled through `/messages` or closed from stored rows, a tombstone's successor joined by room ID with the held direct flag copied and no shared-document edit, the wording of a leave the guest's own server wrote for it when its room stops allowing guests, the publication of what was held when the upgrade's member owner starts, and `sync.carryHeld` from a store retired `replacedAtUpgrade` | 1.36 |

From PN:

| # | Need | Why |
|---|------|-----|
| P1 | The ownership coordinator runs `StoreCustody.check` before acquisition and `IdentityGate.onAcquire(bootSession:)` in the first fenced transaction; tears down EI owner components on yield and fence, after an in-flight refresh committed or 5 s (1.10) and after `CustodyMirror` finished its in-flight Keychain write (1.7); re-reads the registry stage under `owner.lock` and refuses accounts that are not `active` or `softLoggedOut`; yields an owned account at once when its stage becomes `loggingOut(_)` (cancel `/sync` work, no reconciler last pass, mirror finished, lock released); provides `acquireForWipe(account)` for the logout journal, which consumes the process's own lease when it still owns the account (1.11) | 1.7, 1.11 |
| P2 | Health notices while the app is closed for `waitingForKey` (interaction required, denied, locked), `keyMissing`, `retired(reason)` and `softLoggedOut` | C2, C56 |
| P3 | `NotificationWipe.removeDelivered(account:)`, conforming to EI's `NotificationWiping` protocol and called by `wipingLocal` under the wipe lease, removes every delivered notification with the account's prefix, lists again 1 s and 5 s later for an add macOS listed late, and writes nothing to the store; `RegistryJournalRunner` hosted in both app and agent runtimes | 1.11 |
| P4 | A notification for verification requests recorded by the agent; activating it opens the flow in the app after handover (designed: PN 1.7.3 `verificationRequest` alert, PN-S49) | 1.24 |
| P5 | One bundle and one executable for both roles: the launchd job runs `Contents/MacOS/Fabric` with the headless-role argument (K12); `bundle.sh` (ES 1.12) signs with the owner's Apple Development certificate and refuses a designated requirement without `anchor apple generic` or with a `cdhash`; the OAuth and SSO callback scheme in the app's `Info.plist` (backbone 1.4). In the unattended platform suite of wave 0 (PLAN W0.7), PN-P5 `headlessRoleSharesPermissionAndKeychainAcrossRebuilds` (headless-role permission and silent Keychain read of an item the UI role created, before and after a rebuild) re-checks K12's read on the real bundle, and EI's `headlessRoleUpdatesAppKeychainItemSilently` checks the update the custody mirror needs | 1.6 |
| P6 | `SystemEvents` session-unlock and wake events delivered to `KeyCustodian` | 1.6 |
| P7 | `NotificationRelevance` (`candidate`, `muted`) for an encrypted event, so UTDs of notify candidates get `RedecryptPriority.notifyCandidate` and on-demand backup fetches in the agent | 1.20, 1.27 |
| P8 | `AccountContext.access` from the registry row re-read under the lock, the guest profile's runtime parts (no `CrossSigningDriver`, no `CrossSigningReadinessLoop`, no backup or secret jobs), and re-composition by teardown and re-acquisition when the access changes (`YieldReason.accessChanged`, PN 1.3.2, 1.3.7) | 1.36 |
| P9 | In member owners: the user's retired accounts read from the registry before the first transaction, given to `RetiredSessionsDriver` and to `e2ee.salvageRetired` through FabricRuntime's implementation of the salvage source protocol (custody check for the key, `StoreOpening` readers); in the app: `CreationRecovery` over every `creating` row when the runtime starts, before the coordinator acquires any account (PN 1.3.3, 1.3.7) | 1.9, 1.11, 1.12 |

From ES:

| # | Need | Why |
|---|------|-----|
| S1 | Endpoint definitions for every operation of 3.1; `AuthenticationFailure.tokenRejected(generation:softLogout:)`; `CredentialSource` with `current() async -> CredentialRead` and `tokenRejected(...) async -> CredentialRecovery` (with the cases of section 7) | 1.10 |
| S2 | Coordinator per-server breakers and negative caches applied to `/keys/query` and `/keys/claim` users by server | 1.14, 1.15 |
| S3 | `WebAuthenticator` for OAuth, SSO, UIA fallback pages and account-management URLs | 1.9 |
| S4 | UI: SAS emoji with the generated descriptions, decimal, QR display and camera scanning (camera availability reported so EI advertises `m.qr_code.scan.v1` only when possible); recovery entry; verdict banners with their single repair; UTD "why" panel; authenticity decorations and room shields; keys-at-risk and other consent dialogs that construct `DestructiveConsent`; blocked-send actions; sessions list | 1.20 to 1.28 |
| S5 | FabricMedia decrypts through `AttachmentDecryptor` and exposes plaintext only after `.hashMatches` | 1.29 |
| S6 | Capability reader (`m.change_password`, `m.3pid_changes`, `m.profile_fields` with `m.set_displayname` and `m.set_avatar_url`, `m.account_moderation`, OAuth metadata): built as `AccountManagementPolicy` and `ServerAccountPermissions` in FabricAccount over ES's stored facts (`StoredPolicyFacts`, CR-W5-12; a guest reads the capabilities as absent, CR-W5-18) | `AccountManagement` (1.34) |
| S7 | `GuestAdmission` with the version that added each entry, and the coordinator's guest rule for requests carrying a guest token (ES 1.2.7, 1.3.7); `TokenAccess` and `CredentialRead.token` with it (FabricAPI); `RegisterRequest.guestAccessToken`; no URL preview for a guest (ES 1.5.8); the sign-in model's guest entry (`SignInOptions.guest`, `SignInModel.continueAsGuest(name:)`, ES 1.4.3); the guest pages, the upgrade sheet, the removal's "Leave conversations" and `AccountCapabilities` (ES 1.4.7) | 1.36 |

---

## 6. Backbone issues

Each issue was decided in the integration revision and applied in place:

| # | Issue | Decision |
|---|-------|----------|
| 1 | `sessionEnded` merges soft logout and device destruction | Accepted: `CredentialRecovery.softLoggedOut` and `.deviceRevoked` (backbone 5.1). |
| 2 | Post-wipe server logout cannot be an intent | Accepted: 4.1 exception, removed from 4.7 (backbone 4.1, 4.7). |
| 3 | Ad-hoc signing breaks unattended Keychain access | Accepted, then revised after the 2026-10-03 probe: one bundle and one executable for both roles, signed with the owner's Apple Development certificate (K10 to K12, backbone 1.4); ad-hoc only for unit-test bundles with `EphemeralSecretStore`. |
| 4 | `SecretRead` is not sufficient on its own | Accepted as stated (no type change; `mismatched` and deadlines are EI's). |
| 5 | Persisted deadlines need a server clock | Accepted with a sharper definition: `ServerInstant` is the homeserver's clock from the HTTP `Date` header, never `origin_server_ts + age`, because tuwunel's age carries the sending server's skew (backbone 3.7, F21). EI's persisted deadlines (fallback retention, verification expiry, one repair per hour, rotation by time, the bundle window) use it. |
| 6 | `issuedAtCommit` and `continuity` on the normalised batch | Accepted (backbone 2.1, `NormalizedSegment`). |
| 7 | `KeyCustodian` thread; `HostIdentity` island | Accepted (backbone 6.1, 1.6), the island also reads the boot session (F20). |
| 8 | `RoomFactsSource` wording | Accepted (backbone 10.2). |
| 9 | Agent access wording | Accepted (backbone 10.1). |

## 7. Backbone changes requested

| # | Change | Decision |
|---|--------|----------|
| R1 | Split `CredentialRecovery.sessionEnded` | Applied (backbone 5.1), with ES's `retryLater` and `notSignedIn`. |
| R2 | Registry-journal logout exception | Applied (backbone 4.1). |
| R3 | Signing rule | Applied (backbone 1.4); revised in round two for the Apple Development certificate and the single bundle (requested in `attacks/round2/RESOLUTION-e2ee-edge-plan.md`). |
| R4 | `HostIdentity.swift` island; `KeyCustodian` thread | Applied (backbone 1.6, 6.1). |
| R5 | `ServerInstant` persisted | Applied with the `Date`-header definition (backbone 3.7). |
| R6 | `issuedAtCommit`, `continuity` | Applied (backbone 2.1). |
| R7 | Signposts `crypto.keyShare`, `identity.keychain` | Applied (backbone 7.5). |
| R8 | `org.matrix.msgid` beside `app.fabric.trace` | Applied (backbone 7.4). |
| R9 | 10.2 rows for EI's interfaces | Applied (backbone 10.2). |
| R10 | `SecretBytes` zeroes its buffer on deinit | Applied: FabricCore `SecretBytes` contract (best effort, documented as defence in depth). |
| R11 | `KeychainDouble`, `HostIdentityDouble` (with a boot-session control), seeded `RandomBytes` | Applied (FabricTestDoubles EI folder). |
| R12 | Reveal allowlist entries | Applied (`scripts/reveal-allowlist.txt`, plus `RegistryJournalRunner` on the consent allowlist, 1.11). |

---

## Appendix. Superseded facts

These rows measured ad-hoc, self-signed or two-bundle signing setups that the
design no longer uses. They keep their numbers so references resolve; the last
column names what replaced each one.

| Id | What it recorded | Replaced by |
|----|------------------|-------------|
| K1 | With an ad-hoc signature the Keychain item ACL records `cdhash`, so any rebuild loses silent access to the item. | K11 and K12: the Apple Development designated requirement has no per-build hash (backbone F23, 1.4). |
| K4 | A measurement with a self-signed identity, which Fabric never uses. | K10 and K11. |
| K8 | Signing from a keychain file outside the search list. | K11: the owner's Apple Development certificate in the login keychain (backbone F23, 1.4). |
| K9 | Two bundles sharing a self-signed identity. | K12 for the single bundle (backbone F23, 1.4). |
