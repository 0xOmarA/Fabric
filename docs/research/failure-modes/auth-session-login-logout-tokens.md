# Failure modes: authentication, sessions, login/logout, tokens

Research for Fabric (native macOS Matrix client with a background agent that
shares the session). Every link was validated against the harvested corpus.

## Overview

The digest matched 1350 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| matrix-authentication-service | 357 | element-ios | 59 |
| element-web | 311 | matrix-js-sdk | 41 |
| synapse | 122 | matrix-react-sdk | 40 |
| element-x-ios | 87 | element-desktop | 21 |
| element-android | 80 | sliding-sync | 20 |
| matrix-rust-sdk | 79 | hydrogen-web | 17 |
| element-x-android | 63 | others | 53 |

By year: 2015=2, 2016=17, 2017=21, 2018=15, 2019=51, 2020=112, 2021=73,
2022=96, 2023=167, 2024=290, 2025=303, 2026=203.

The curve tracks token lifetimes. Before 2022, access tokens never expired, and
the complaints were about:

- sessions or keys lost from browser storage ([element-web#2726](https://github.com/element-hq/element-web/issues/2726), 2016)
- spontaneous logouts on iOS ([element-ios#1643](https://github.com/element-hq/element-ios/issues/1643), 2017-2021)
- SSO redirect problems ([element-web#12830](https://github.com/element-hq/element-web/issues/12830))

Refresh tokens arrived in 2022 ([matrix-react-sdk#7802](https://github.com/matrix-org/matrix-react-sdk/pull/7802), [element-ios#5293](https://github.com/element-hq/element-ios/pull/5293)),
followed by OIDC/MAS from 2023 with 5-minute access tokens. These turned every
latent race, every network blip and every storage failure into a forced logout.
2024-2026 is dominated by "random logouts" with `M_UNKNOWN_TOKEN: Token is not
active`, which recur release after release ([element-web#27914](https://github.com/element-hq/element-web/issues/27914) 2024,
[element-web#29816](https://github.com/element-hq/element-web/issues/29816) 2025, [element-web#31229](https://github.com/element-hq/element-web/issues/31229) 2025, [element-web#34834](https://github.com/element-hq/element-web/issues/34834)
2026).

Each forced logout typically creates a new device. The user must re-verify, and
any history not in key backup is lost. These failures cost far more than an
interrupted session.

Fabric runs two processes (the app and the background agent) sharing one session.
That is exactly the setup in which rust-sdk had to add a cross-process refresh
lock ([matrix-rust-sdk#2418](https://github.com/matrix-org/matrix-rust-sdk/issues/2418)).

---

## A1. Refresh-token rotation races: the consumed refresh token is reused, so the session dies

- **Severity:** critical, frequent on OIDC/MAS deployments. **ARCHITECTURAL**
  (process model, concurrency, persistence ordering).
- **Symptom:**
  - "User gets logged out by the server randomly while using OIDC", with
    `InvalidGrant: The provided access grant is invalid, expired, or revoked`
    ([element-x-android#1153](https://github.com/element-hq/element-x-android/issues/1153), S-Critical).
  - Spontaneous logouts ([element-x-android#2236](https://github.com/element-hq/element-x-android/issues/2236), [element-x-ios#3175](https://github.com/element-hq/element-x-ios/issues/3175),
    [element-x-ios#3845](https://github.com/element-hq/element-x-ios/issues/3845), [element-x-ios#4292](https://github.com/element-hq/element-x-ios/issues/4292), [element-web#26628](https://github.com/element-hq/element-web/issues/26628),
    [element-web#29209](https://github.com/element-hq/element-web/issues/29209)).
  - "Token is not active" ([element-web#29816](https://github.com/element-hq/element-web/issues/29816), [element-web#29588](https://github.com/element-hq/element-web/issues/29588),
    [element-web#30834](https://github.com/element-hq/element-web/issues/30834)).
  - A 401 on /sync after 5 minutes idle ([element-web#33039](https://github.com/element-hq/element-web/issues/33039)).
  - "Authorization grant already used" ([element-web#32043](https://github.com/element-hq/element-web/issues/32043)).
- **Root cause:** rotating refresh tokens are single-use. Four distinct paths led
  to reuse:
  - **Multiple processes.** "There is nothing to stop 2 processes encountering an
    UnknownToken error and attempting to refresh at the same time", and an idle
    process can't learn that another process refreshed ([matrix-rust-sdk#2418](https://github.com/matrix-org/matrix-rust-sdk/issues/2418)).
    The fix was a cross-process lock plus a hash of the current tokens in the
    database, reloading tokens from the keychain when the hash differs
    ([matrix-rust-sdk#2440](https://github.com/matrix-org/matrix-rust-sdk/pull/2440)).
  - **In-process races.** Requests already in flight retried with the old token
    after a refresh ("the old token gets re-used, even if a correct has just
    become available") ([element-web#27914](https://github.com/element-hq/element-web/issues/27914)).
  - **Suspension between refresh and use.** The SDK refreshed, the laptop slept
    more than 5 minutes, the new access token expired, and the retry failed and
    was treated as a full logout ([matrix-js-sdk#4818](https://github.com/matrix-org/matrix-js-sdk/issues/4818), fixed by
    [matrix-js-sdk#4819](https://github.com/matrix-org/matrix-js-sdk/pull/4819)).
  - **Persistence failure.** A failed IndexedDB write of the new tokens fell back
    to localStorage, but reads preferred the stale IndexedDB copy. The
    already-consumed refresh token was then used, the server answered 400, and the
    client "responds by deleting all local data", silently and without logging
    ([element-web#34866](https://github.com/element-hq/element-web/issues/34866), 2026).
  - Server bugs added to this: MAS's compat `/refresh` marked the newly issued
    token as consumed ([matrix-authentication-service#4883](https://github.com/element-hq/matrix-authentication-service/issues/4883), fixed by
    [matrix-authentication-service#5496](https://github.com/element-hq/matrix-authentication-service/pull/5496)).
  - Deadlocks appeared when a refresh callback itself made authenticated requests
    ([matrix-js-sdk#5475](https://github.com/matrix-org/matrix-js-sdk/issues/5475)), and in Android delegate threading
    ([element-x-android#6863](https://github.com/element-hq/element-x-android/pull/6863)).
- **Triggers:** an app plus extension or NSE (on Fabric: the app plus background
  agent), multiple tabs or profiles ([element-web#32043](https://github.com/element-hq/element-web/issues/32043)), sleep/hibernation
  ([element-web#32036](https://github.com/element-hq/element-web/issues/32036)), a killed process between receiving and persisting new
  tokens, keychain write failures, and short token TTLs (MAS default 5 minutes).
- **Affected:** Element X Android and iOS 2023-2025, element-web and desktop
  2024-2026, MAS 2025-2026.
- **Fix history:**
  - The rust-sdk cross-process lock was a redesign (2023).
  - js-sdk got three rounds of patches ([matrix-js-sdk#4731](https://github.com/matrix-org/matrix-js-sdk/pull/4731),
    [matrix-js-sdk#4819](https://github.com/matrix-org/matrix-js-sdk/pull/4819), [matrix-js-sdk#5106](https://github.com/matrix-org/matrix-js-sdk/pull/5106)).
  - It is still recurring in 2026.
- **Invariant:**
  - Token state is owned by a single `TokenStore` with a cross-process mutex
    (file lock or SQLite `BEGIN IMMEDIATE`). At most one refresh is in flight
    across all Fabric processes for a session.
  - Refresh sequence:
    1. Take the lock.
    2. Re-read tokens from the keychain. If they differ from those that failed,
       use them and skip the refresh.
    3. Call the token endpoint.
    4. Durably write the new pair (keychain write confirmed, generation number
       bumped) *before* releasing the lock or using the new access token.
  - Requests carry the token generation they used. A 401 for an older generation
    retries with the current token without refreshing.
  - On wake from sleep, tokens are re-read and refreshed proactively if within the
    expiry skew.
- **Regression test:** needs a fault-injecting auth layer. Use tuwunel with
  refresh tokens enabled (`refresh_token: true` on `/login`, short TTL if
  configurable), or a mock OAuth token endpoint that enforces single use.
  1. Start app and agent.
  2. Make both hit 401 simultaneously, via the proxy expiring the access token.
     Assert exactly one `POST /refresh` (or token endpoint call) and both
     processes continue.
  3. SIGKILL the app after the token endpoint responds but before the keychain
     write (hook), then restart. Fabric must not reuse the consumed token. It
     must either have persisted the new pair or detect `invalid_grant` and enter
     soft logout, never wipe.
  4. SIGSTOP the agent for longer than the TTL right after refresh, then SIGCONT.
     It must re-read and continue.

## A2. Transient failures treated as authentication failures; startup needs the network for auth metadata, causing forced logout

- **Severity:** critical, frequent (laptops, trains, VPNs, auth-server outages).
  **ARCHITECTURAL** (error taxonomy and startup ordering).
- **Symptom:**
  - "Element is logged out if started when no server connection is available"
    ([element-web#34834](https://github.com/element-hq/element-web/issues/34834), S-Critical, 2026, fixed by [element-web#34918](https://github.com/element-hq/element-web/pull/34918)).
  - "TokenRefresher cannot be created without connection to MAS". The real-world
    repro is starting the laptop on a train before WiFi connects, then getting
    "force logged out. Hopefully you have your recovery key at hand"
    ([element-web#31229](https://github.com/element-hq/element-web/issues/31229)).
  - Logged out on start-up when the network is down ([element-desktop#2739](https://github.com/element-hq/element-desktop/issues/2739),
    [element-web#32528](https://github.com/element-hq/element-web/issues/32528)).
  - Logged out after hibernation or a VPN switch ([element-web#32036](https://github.com/element-hq/element-web/issues/32036), 35
    comments).
  - A token-refresh failure for any reason ended the session
    ([element-web#27914](https://github.com/element-hq/element-web/issues/27914)).
  - A homeserver with a broken database returned errors and the client destroyed
    the session ([element-web#29517](https://github.com/element-hq/element-web/issues/29517)).
- **Root cause:**
  - **Misclassified failures.** Network errors, timeouts and 5xx from the token
    endpoint were mapped to "refresh failed", which mapped to logout.
  - **Construction needs the network.** The OIDC token refresher fetched issuer
    metadata at construction, so offline startup produced no refresher, and the
    first expiry produced "Unable to refresh token - no refresh token or refresh
    function", then logout ([matrix-js-sdk#5077](https://github.com/matrix-org/matrix-js-sdk/issues/5077), fixed by lazy init in
    [matrix-js-sdk#5106](https://github.com/matrix-org/matrix-js-sdk/pull/5106)).
  - **The same pattern in rust-sdk.** `/versions` started requiring a token
    refresh behind MAS ([matrix-rust-sdk#5816](https://github.com/matrix-org/matrix-rust-sdk/issues/5816)), and building the `SyncService`
    then failed whenever `/versions` failed. Enabling refresh on that path
    deadlocked ([matrix-rust-sdk#5845](https://github.com/matrix-org/matrix-rust-sdk/issues/5845)).
- **Triggers:** offline launch, captive portals, the auth issuer reachable only on
  VPN, auth-server outages, sleep longer than the TTL, and a server that is down
  or misconfigured.
- **Affected:** element-web and desktop 2016 (can't even log out while the server
  is down: [element-web#2289](https://github.com/element-hq/element-web/issues/2289)) through 2026, element-ios
  ([element-ios#5846](https://github.com/element-hq/element-ios/issues/5846)), element-android ([element-android#7652](https://github.com/element-hq/element-android/issues/7652)), rust-sdk
  2025.
- **Fix history:** patched case by case (lazy refresher, offline startup fix). No
  shared classification layer, so it recurs with each new code path.
- **Invariant:**
  - A session ends only on a definitive server statement:
    - `M_UNKNOWN_TOKEN` with `soft_logout: false` after a successful re-read and
      refresh attempt, or
    - `invalid_grant` from the token endpoint.
  - Even then it goes to `SoftLoggedOut`, not deletion (see A4).
  - Transport errors, timeouts, DNS/TLS failures, 5xx, non-JSON or HTML bodies,
    and metadata-fetch failures keep the session and retry with backoff.
  - OIDC issuer metadata and the token endpoint URL are persisted at login and
    reused offline.
  - Startup performs no blocking network request before showing the logged-in UI.
- **Regression test:**
  1. Fabric logged in via tuwunel. Quit. Wait past the access-token TTL (inject
     the clock or a short TTL). Launch with the proxy refusing all connections.
  2. Assert Fabric shows cached rooms and "offline", and keeps its session.
  3. Re-enable the network. Assert one refresh, then sync resumes with the same
     device ID.
  4. Variants: the token endpoint returns 503, 502 HTML, and connection reset.
     None may log out.
  5. The proxy returns `401 M_UNKNOWN_TOKEN soft_logout:true`: soft-logout UI,
     data kept.

## A3. Credentials or store keys unreadable or lost in OS secure storage: "Unable to restore session", spontaneous logout

- **Severity:** critical, occasional. **ARCHITECTURAL** (secret storage, launch
  sequencing, two processes sharing secrets).
- **Symptom:**
  - "Unable to restore session" due to a lost pickle key, which encrypts both the
    access token and the whole crypto database ([element-desktop#1816](https://github.com/element-hq/element-desktop/issues/1816), 28
    comments, 2024-2025; [element-web#32521](https://github.com/element-hq/element-web/issues/32521), 2026).
  - Session lost on restart ([element-desktop#1853](https://github.com/element-hq/element-desktop/issues/1853)).
  - "safeStorage backend changed from kwallet6 to plaintext ... cannot migrate"
    broke Desktop overnight ([element-desktop#2822](https://github.com/element-hq/element-desktop/issues/2822)).
  - Keys in the keyring unusable after the keyring unlocks
    ([element-web#32279](https://github.com/element-hq/element-web/issues/32279)).
  - Windows reinstall auto-logs into the old session because credentials weren't
    purged ([element-web#32019](https://github.com/element-hq/element-web/issues/32019)).
  - "Missing session data" ([element-desktop#1708](https://github.com/element-hq/element-desktop/issues/1708), [element-desktop#1709](https://github.com/element-hq/element-desktop/issues/1709),
    [element-web#20396](https://github.com/element-hq/element-web/issues/20396)).
  - "Session Data Randomly Wiped Away" ([element-web#32276](https://github.com/element-hq/element-web/issues/32276)).
  - Android KeyStore crashes ([element-android#6768](https://github.com/element-hq/element-android/issues/6768),
    [element-android#6769](https://github.com/element-hq/element-android/issues/6769)).
  - Accessing `session_database.key` before creation crashed launch
    ([element-x-android#2846](https://github.com/element-hq/element-x-android/issues/2846)).
  - Firefox lost the session and keys in 2016 ([element-web#2726](https://github.com/element-hq/element-web/issues/2726)).
  - On iOS, spontaneous logouts for years: the app launched in the background
    before protected data was available, and "the system is not ready to provide
    us with user credentials" was interpreted as "no session", which showed the
    login screen. Logging in again created a new device and lost E2EE history
    ([element-ios#1643](https://github.com/element-hq/element-ios/issues/1643)).
- **Root cause:** secret-store unavailability (locked keyring, background launch
  before unlock, backend change) was indistinguishable from absence. Secrets and
  the data they protect lived in different stores with no consistency check.
- **Triggers:** launch-at-login before keychain unlock, a locked or switched
  keyring (Linux), OS upgrades, reinstall, app sandbox and access-group changes,
  and app plus extension or agent access to the same item.
- **Relevance to Fabric:** the background agent launches at login via SMAppService
  and must read the same tokens and DB key as the app.
- **Invariant:**
  - Secrets live in the macOS data-protection keychain under one access group
    shared by the app and agent, with `kSecAttrAccessibleAfterFirstUnlock`.
  - Reading returns `available(secret) | unavailable(reason) | absent`.
    `unavailable` (for example `errSecInteractionNotAllowed`) keeps the session and
    retries on unlock or wake notifications.
  - Only `absent` together with an absent local store means logged out.
  - The DB-key and token items are written atomically with a generation number
    mirrored in the DB, and a mismatch is a recoverable error, never a wipe.
- **Regression test:**
  1. Unit-level, with keychain behind a protocol: simulate
     `errSecInteractionNotAllowed` at agent launch. The agent waits and retries,
     with no login prompt, no new device and no wipe.
  2. Integration: delete the keychain item while keeping the DB. Fabric must
     report "credentials missing", offer re-login *with the same device ID*, and
     keep the crypto store.

## A4. Destructive auto-recovery: on auth or storage errors the client wipes local data and keys

- **Severity:** critical (irreversible loss of message history), occasional.
  **ARCHITECTURAL** (recovery policy).
- **Symptom:**
  - After a refresh failure the client "responds by deleting all local data and
    forcing a re-login with a new device ID" ([element-web#34866](https://github.com/element-hq/element-web/issues/34866)).
  - "My session was destroyed" because a server's database was broken
    ([element-web#29517](https://github.com/element-hq/element-web/issues/29517)).
  - After an automatic upgrade, the client offered to "fix" a version mismatch "by
    deleting all my encrypted messages from the device"
    ([element-web#31607](https://github.com/element-hq/element-web/issues/31607)).
  - An "Unable to restore session" modal, once dismissed by a click outside,
    destroyed the session ([element-web#35272](https://github.com/element-hq/element-web/issues/35272)).
  - The iOS background store cleared the main file store when the stream token was
    missing ([matrix-ios-sdk#1485](https://github.com/matrix-org/matrix-ios-sdk/pull/1485)).
  - Changing the password logged out all devices and destroyed E2EE history
    ([element-web#2671](https://github.com/element-hq/element-web/issues/2671), 2016).
  - Users locked out by login bugs had no recovery path ([element-web#14546](https://github.com/element-hq/element-web/issues/14546)).
- **Root cause:** "start fresh" was the default recovery for any inconsistency,
  because the architecture had no per-component repair path.
- **Invariant:**
  - Fabric never deletes the crypto store, keys, tokens or message cache
    automatically.
  - Inconsistencies move components into a degraded state with repair actions:
    resync room, re-authenticate the same device, rebuild an index.
  - Data deletion needs explicit user action, after showing whether keys are
    backed up, and is never bound to modal dismissal.
  - Soft logout preserves everything.
- **Regression test:** a fault matrix where each of these is injected, and
  asserting the crypto store file and its key are byte-identical afterwards, with
  the device ID unchanged:
  - the token endpoint returns `invalid_grant`
  - `/sync` returns `M_UNKNOWN_TOKEN soft_logout:false`
  - the DB opens with a schema version newer than the code
  - the keychain is unavailable
  - the server returns 500 for everything

## A5. Soft logout and re-authentication flows broken

- **Severity:** major, occasional (enterprise deployments with session lifetimes).
  Mostly local, needing an explicit session state model.
- **Symptom:**
  - Soft logout showed only the first login flow, so a password user faced
    SSO-only buttons ([element-web#21099](https://github.com/element-hq/element-web/issues/21099)).
  - Re-login after soft logout "permanently" broke crypto for the session
    ([element-web#20648](https://github.com/element-hq/element-web/issues/20648)).
  - SSO soft-logout restore failed ([element-web#25957](https://github.com/element-hq/element-web/issues/25957)).
  - Refresh tokens caused automatic soft logout when IndexedDB was unavailable
    ([element-web#21098](https://github.com/element-hq/element-web/issues/21098)).
  - Crash loops on the soft-logout screen ([element-ios#5846](https://github.com/element-hq/element-ios/issues/5846),
    [element-ios#5881](https://github.com/element-hq/element-ios/issues/5881)).
  - Broken UI when the server offers SSO plus password ([element-android#5311](https://github.com/element-hq/element-android/issues/5311),
    [element-android#5192](https://github.com/element-hq/element-android/issues/5192)).
  - Crash signing back in ([element-android#5701](https://github.com/element-hq/element-android/issues/5701)).
  - An invalid access token not noticed at all ([element-x-ios#297](https://github.com/element-hq/element-x-ios/issues/297)).
- **Invariant:**
  - `SessionState = active | softLoggedOut(userId, deviceId) | loggedOut`.
  - In `softLoggedOut`, all stores stay open, background sync pauses, and
    re-authentication offers every server flow but is constrained to the same user
    ID and device ID.
  - The crypto machine is reused, not rebuilt.
- **Regression test:**
  1. tuwunel: Fabric logged in. The admin API invalidates the token, or the proxy
     returns `soft_logout:true`.
  2. Fabric re-logs in with a password. Assert the same `device_id`, the same
     identity keys (`/keys/query` unchanged), the sync token resumes, and old
     messages still decrypt.

## A6. OIDC/OAuth integration fragility: discovery, redirects, grant reuse, clock skew

- **Severity:** major, frequent since 2023. Local, but needs disciplined
  implementation.
- **Symptom:**
  - Discovery:
    - The issuer path was truncated when building `/.well-known/openid-configuration`
      ([element-web#34316](https://github.com/element-hq/element-web/issues/34316)).
    - `.well-known/openid-configuration` was required ([matrix-js-sdk#5304](https://github.com/matrix-org/matrix-js-sdk/issues/5304)).
    - A 404 on `/auth_metadata` produced a vague "couldn't reach this homeserver"
      ([element-x-android#4556](https://github.com/element-hq/element-x-android/issues/4556)).
    - Well-known config for the default server wasn't discovered
      ([element-web#26466](https://github.com/element-hq/element-web/issues/26466)).
    - Synapse broke MAS under a subpath ([synapse#19184](https://github.com/element-hq/synapse/issues/19184)).
  - Redirects:
    - The callback was not picked up by `ASWebAuthenticationSession`
      ([element-x-ios#1936](https://github.com/element-hq/element-x-ios/issues/1936)).
    - An invalid desktop redirect URI ([element-desktop#1889](https://github.com/element-hq/element-desktop/issues/1889)).
    - Login went nowhere after SSO ([element-ios#4129](https://github.com/element-hq/element-ios/issues/4129)).
    - The `vector://` scheme ([element-web#12830](https://github.com/element-hq/element-web/issues/12830)).
    - iOS 18 couldn't log in to OIDC ([element-x-ios#3244](https://github.com/element-hq/element-x-ios/issues/3244)).
    - "Authorization grant already used" when Continue was clicked twice
      ([element-web#32043](https://github.com/element-hq/element-web/issues/32043)).
  - Clock skew:
    - The OAuth callback fails if the device clock is a few minutes off, because
      the client requested the `openid` scope and validated `id_token`
      `exp`/`iat` ([element-web#32617](https://github.com/element-hq/element-web/issues/32617), fixed by adopting the spec v1.18 OAuth
      APIs in [element-web#34026](https://github.com/element-hq/element-web/pull/34026) and [matrix-js-sdk#5390](https://github.com/matrix-org/matrix-js-sdk/pull/5390)).
    - QR login failed when the client and server clocks differed, because the
      `Expires` header was read as an absolute time ([matrix-js-sdk#5141](https://github.com/matrix-org/matrix-js-sdk/issues/5141)).
- **Triggers:** non-MAS OIDC providers (Keycloak, Authentik), subpath deployments,
  custom URL schemes, double clicks, skewed clocks, and new OS versions.
- **Invariant:**
  - Use spec OAuth 2.0 (Matrix v1.15+ `/auth_metadata`). Treat the issuer as an
    opaque URL prefix.
  - Don't request `openid`, and don't validate `id_token` timing against the
    local clock. If time is needed, derive it from the server's `Date` header with
    a skew tolerance.
  - On macOS, use `ASWebAuthenticationSession` with the registered custom scheme.
  - Use one authorization attempt per `state` value, and ignore duplicate
    callbacks.
  - Each failure stage maps to a specific error.
- **Regression test:** a mock OAuth server (local) with issuer `/realms/master`.
  Run the login with the device clock skewed by +10 minutes (injected clock): it
  succeeds. Deliver the callback twice: one code exchange. A 404 on
  `/auth_metadata` must fall back to password login if `/login` offers it, with a
  precise error otherwise.

## A7. Post-login device setup incomplete and not retried

- **Severity:** major, occasional. **ARCHITECTURAL** (setup as a persisted,
  resumable state machine).
- **Symptom:**
  - Device E2E keys never uploaded after OIDC login, so others see "doesn't
    support encryption" ([element-x-android#5811](https://github.com/element-hq/element-x-android/issues/5811), S-Critical).
  - Cross-signing publish failed once and "we give up trying"
    ([element-web#27253](https://github.com/element-hq/element-web/issues/27253)).
  - The initial session wasn't verified for SSO accounts ([element-web#27657](https://github.com/element-hq/element-web/issues/27657)),
    and keys weren't set at first login ([element-web#27536](https://github.com/element-hq/element-web/issues/27536)).
  - A 401 on `/keys/device_signing/upload` with SSO ([synapse#18270](https://github.com/element-hq/synapse/issues/18270)).
  - "Error uploading one-time keys" on login ([element-web#13217](https://github.com/element-hq/element-web/issues/13217)).
  - No pusher registered after the second login, so no notifications
    ([element-x-ios#2602](https://github.com/element-hq/element-x-ios/issues/2602)).
  - Stuck at "Verification Complete" ([element-x-ios#3778](https://github.com/element-hq/element-x-ios/issues/3778)), and verification
    stuck after creating an OIDC account ([element-android#8673](https://github.com/element-hq/element-android/issues/8673)).
  - Signing out before joining an E2EE room left the account unverifiable
    ([element-web#28112](https://github.com/element-hq/element-web/issues/28112)).
- **Root cause:** first-run bootstrap was a one-shot sequence in UI code. A failure
  at any step (UIA, network, killed app) left the device half-configured, with no
  re-check on later launches.
- **Invariant:**
  - `DeviceBootstrap` is a persisted checklist:
    - device keys uploaded
    - OTKs above threshold
    - cross-signing exists and this device is signed
    - key backup configured or explicitly declined
    - background agent registered (SMAppService)
    - notification permission state recorded
  - It is evaluated on every launch and after every login, and each item is
    retried with backoff until done or explicitly declined.
- **Regression test:**
  1. tuwunel: the proxy returns 500 for the first `/keys/upload` after login.
     Fabric completes login.
  2. Within 60 s or on the next launch, keys are uploaded (`/keys/query` from nio
     shows the device).
  3. Kill Fabric between the login response and the keys upload: on restart the
     upload happens.
  4. Log out and in again: the background agent registration is re-established.

## A8. Logout incomplete: stale state, other-account data shown, logout impossible while the server is down

- **Severity:** major, occasional. **ARCHITECTURAL** (session-scoped ownership of
  resources).
- **Symptom:**
  - Stores not wiped on logout, with old `MatrixClient`s kept alive holding access
    tokens ([element-web#5556](https://github.com/element-hq/element-web/issues/5556), open since 2017).
  - A space name from the previous account shown after switching accounts
    ([element-android#3415](https://github.com/element-hq/element-android/issues/3415)).
  - Notifications continue after an auth error, because the pusher was never
    removed ([element-x-ios#1619](https://github.com/element-hq/element-x-ios/issues/1619)).
  - Can't log out after the homeserver disappears ([element-android#7652](https://github.com/element-hq/element-android/issues/7652)) or
    while it is down ([element-web#2289](https://github.com/element-hq/element-web/issues/2289)).
  - The search index can't open after logout and login ([element-web#17437](https://github.com/element-hq/element-web/issues/17437)).
  - Logging into a different homeserver failed in Firefox
    ([element-web#1408](https://github.com/element-hq/element-web/issues/1408)).
  - Opening a register link logged out the current session
    ([element-web#3119](https://github.com/element-hq/element-web/issues/3119)).
  - Logging in again with the same device ID doesn't invalidate old tokens
    server-side ([synapse#6616](https://github.com/element-hq/synapse/issues/6616)).
- **Invariant:**
  - All per-account resources (stores, caches, sync loops, agent registration,
    delivered notifications, pusher, search index) hang off one `Session` object.
    Its teardown is ordered and total.
  - Local logout always completes. Server-side logout (`/logout`, pusher removal)
    is queued and retried, but never blocks.
  - After logout, no object references the old session (verified in tests by
    weak-reference checks).
- **Regression test:**
  1. Fabric logged in as A with the agent running. Log out with the proxy blocking
     the homeserver.
  2. Assert logout completes, the agent stops, delivered notifications are
     removed, and the store directory for A is removed or marked logged out.
  3. Log in as B: no data from A is visible.
  4. When the network returns, the queued `/logout` reaches tuwunel (the token is
     invalid server-side).

## A9. Homeserver discovery and login-flow detection failures

- **Severity:** major, frequent for self-hosters. Local.
- **Symptom:**
  - Element X required `.well-known` with `m.homeserver`
    ([element-x-android#137](https://github.com/element-hq/element-x-android/issues/137)), then ignored it ([element-x-android#1460](https://github.com/element-hq/element-x-android/issues/1460)).
  - "We couldn't reach this homeserver" for many different causes
    ([element-x-android#4556](https://github.com/element-hq/element-x-android/issues/4556), [element-x-android#954](https://github.com/element-hq/element-x-android/issues/954),
    [element-x-android#1414](https://github.com/element-hq/element-x-android/issues/1414)).
  - A 5 s timeout on `/versions` makes login impossible on slow links
    ([element-web#32718](https://github.com/element-hq/element-web/issues/32718)).
  - Desktop hangs 20-40 s or fails to start when element.io is blocked, even with
    a custom homeserver ([element-desktop#2755](https://github.com/element-hq/element-desktop/issues/2755)). Also in 2019:
    [element-web#9828](https://github.com/element-hq/element-web/issues/9828).
  - Sign-in broken on servers with registration disabled
    ([element-android#5874](https://github.com/element-hq/element-android/issues/5874)), the SSO option disappeared
    ([element-android#6827](https://github.com/element-hq/element-android/issues/6827)), and SAML-only servers crashed
    ([element-android#4969](https://github.com/element-hq/element-android/issues/4969)).
  - Own-TLD servers unusable ([element-desktop#2419](https://github.com/element-hq/element-desktop/issues/2419)).
  - A space in the FQDN killed the app ([element-android#7559](https://github.com/element-hq/element-android/issues/7559)), and IDN domains
    were broken ([element-android#8668](https://github.com/element-hq/element-android/issues/8668)).
- **Invariant:**
  - Discovery follows the spec:
    - `.well-known` is optional
    - `base_url` is validated by `/versions`
    - login flows come from `GET /login` and `/auth_metadata`
  - Each step reports a specific typed error.
  - Timeouts are generous (at least 30 s) and cancelable by the user.
  - Fabric contacts no host other than the user's homeserver, its declared
    identity server and its declared auth issuer.
- **Regression test:**
  1. tuwunel on `127.0.0.1:port`. The proxy serves `.well-known` on a different
     host and port pointing to it: login works.
  2. Remove `.well-known`: login with the direct URL works.
  3. The proxy delays `/versions` by 15 s: login waits and succeeds.
  4. Block all non-homeserver hosts (DNS sinkhole): no startup delay.

## A10. User-interactive auth dead-ends (SSO/OIDC accounts, interrupted resets)

- **Severity:** major, occasional. Local, but needs a generic UIA state machine.
- **Symptom:**
  - The "Re-Authentication Needed" dialog spins forever ([element-android#6490](https://github.com/element-hq/element-android/issues/6490),
    21 reactions).
  - Can't delete devices with SSO, because a password prompt appears
    ([element-web#22867](https://github.com/element-hq/element-web/issues/22867)).
  - Can't close an SSO account ([element-web#10847](https://github.com/element-hq/element-web/issues/10847)) or a Sign in with Apple
    account ([element-ios#4685](https://github.com/element-hq/element-ios/issues/4685)).
  - "Reset cryptographic identity" spins forever, and an interrupted reset leaves
    the account unable to reset again ([element-web#34642](https://github.com/element-hq/element-web/issues/34642)).
  - Abandoning a reset at the UIA step leaves a broken device and later wipes the
    private cross-signing keys ([matrix-js-sdk#5566](https://github.com/matrix-org/matrix-js-sdk/issues/5566)).
  - Aborting a cross-signing reset halfway leaves the account broken
    ([element-web#13338](https://github.com/element-hq/element-web/issues/13338), 2020).
- **Invariant:**
  - UIA is a generic resumable state machine (`stages`, `session`, `completed`)
    supporting password, SSO fallback (web view), OAuth account-management
    redirect, and email.
  - Multi-step security operations (identity reset, cross-signing bootstrap) are
    transactional: either new keys are fully published and stored, or the old
    state remains usable. Progress is persisted and restartable.
- **Regression test:** tuwunel requires UIA for `/keys/device_signing/upload`.
  Fabric begins a cross-signing reset, then the process is killed after the UIA
  401 and before completion. On restart the old identity still works and the reset
  can be restarted to completion.

## A11. Tokens and secrets leak into logs, URLs or error UI

- **Severity:** major (security), occasional. Local, enforced by types.
- **Symptom:**
  - An error dialog leaked the access token ([element-web#5139](https://github.com/element-hq/element-web/issues/5139)).
  - A push-rules fetch leaked the token ([element-web#5551](https://github.com/element-hq/element-web/issues/5551)).
  - Access tokens written to iOS logs ([element-ios#2068](https://github.com/element-hq/element-ios/issues/2068)).
  - Passwords in debug output ([matrix-js-sdk#315](https://github.com/matrix-org/matrix-js-sdk/issues/315)).
  - Historically, tokens in query strings (`access_token=`) for sync and media.
- **Invariant:**
  - The `AccessToken` and `RefreshToken` types have redacted `description` and
    `debugDescription`, with no `Codable` to logs.
  - Only the HTTP layer reads the raw value, and only into the `Authorization`
    header, never URLs.
  - `os.Logger` interpolation of these types is impossible (compile-time).
  - Tests export logs via OSLogStore and grep for the test tokens.
- **Regression test:**
  1. Run the full integration suite with distinctive token strings.
  2. Export logs and crash or diagnostic outputs, and assert zero occurrences.
  3. Error dialogs for failed requests contain no URL query with a token.

## A12. Requests that bypass the central authenticated client (media, widgets, calls)

- **Severity:** major, frequent around authenticated media (2024) and MatrixRTC
  (2026). **ARCHITECTURAL** (one HTTP stack).
- **Symptom:**
  - Attachments fail when service workers fail to start, because authenticated
    media relied on a service worker to inject headers ([element-web#29865](https://github.com/element-hq/element-web/issues/29865),
    [element-web#29398](https://github.com/element-hq/element-web/issues/29398)).
  - Widgets missing the access token ([element-web#27249](https://github.com/element-hq/element-web/issues/27249)).
  - Element Call's `rtc/transports` request was sent without an Authorization
    header, so calls failed with `MISSING_MATRIX_RTC_TRANSPORT`
    ([element-call#3825](https://github.com/element-hq/element-call/issues/3825), [element-call#3941](https://github.com/element-hq/element-call/issues/3941)).
- **Invariant:**
  - Every homeserver request, including media download and thumbnails, goes
    through one `HomeserverClient` that adds auth, handles 401 and refresh
    (see A1), and applies retry and rate-limit policy.
  - No component builds homeserver URLs with raw `URLSession` calls (enforced by
    making the session private and lint-checking).
- **Regression test:** tuwunel with authenticated media
  (`/_matrix/client/v1/media`). Fabric shows an image and a thumbnail, and avatars
  load. The proxy asserts that every request to tuwunel carried an Authorization
  header except the unauthenticated endpoints in an allow-list
  (`/versions`, `/login` GET, `.well-known`).
