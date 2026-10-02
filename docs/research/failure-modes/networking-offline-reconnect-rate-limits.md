# Failure modes: networking, offline, reconnect, rate limits

Research for Fabric (native macOS Matrix client plus a background agent that
long-polls). Every link was validated against the harvested corpus.

## Overview

The digest matched 2484 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 631 | element-ios | 99 |
| matrix-rust-sdk | 281 | element-call | 96 |
| synapse | 255 | sliding-sync | 76 |
| element-x-ios | 218 | matrix-react-sdk | 65 |
| element-android | 197 | riot-android | 64 |
| element-x-android | 152 | hydrogen-web | 49 |
| matrix-js-sdk | 124 | others | 177 |

By year: 2015=14, 2016=89, 2017=85, 2018=74, 2019=111, 2020=179, 2021=189,
2022=273, 2023=459, 2024=372, 2025=356, 2026=283.

The dominant themes, in order:

1. The sync loop silently stops, or comes back slowly after sleep and network
   changes. This runs from [element-web#544](https://github.com/element-hq/element-web/issues/544) in 2015 ("can still take ages to
   come back online ... after laptop sleep") to [element-x-android#5567](https://github.com/element-hq/element-x-android/issues/5567) in
   2025 ("constantly Syncing and flashing offline warning").
2. Errors are misclassified: local bugs shown as "offline", offline shown as
   "logged out" (see the auth report A2).
3. Retry policy is missing for things that must eventually succeed (to-device,
   OTK claims, joins), or too aggressive for things that never will (keys/query
   loops at 100% CPU, 3pid invites ignoring `retry_after_ms`).
4. Rate limits are handled per call site.
5. Catch-up after long offline periods silently loses history (`limited` syncs
   mishandled).

The 2023 peak is Element X's sliding-sync and rust-sdk "SyncService" era. That
service gained an offline mode only in 2025 ([matrix-rust-sdk#4592](https://github.com/matrix-org/matrix-rust-sdk/pull/4592)), and
exponential backoff was still an open issue in 2026 ([matrix-rust-sdk#6505](https://github.com/matrix-org/matrix-rust-sdk/issues/6505)).

For Fabric the most important lesson is that the network layer must be one
supervised component with a typed error taxonomy, a durable outbound queue,
uniform rate-limit handling and a watchdog. Every Element client grew these
piecemeal and inconsistently.

---

## N1. The sync loop silently stalls or dies

- **Severity:** critical (missed messages, missed notifications), frequent.
  **ARCHITECTURAL** (sync supervisor and concurrency model).
- **Symptom:**
  - Rooms stop updating with no offline banner and no error. Only a restart helps:
    - [element-web#26608](https://github.com/element-hq/element-web/issues/26608) (2023): "no visual indication that Element Desktop
      stopped syncing".
    - [element-x-ios#1388](https://github.com/element-hq/element-x-ios/issues/1388) (macOS Element X stops receiving new messages after
      sitting in the background).
    - [element-x-ios#757](https://github.com/element-hq/element-x-ios/issues/757) (sync stuck after foregrounding).
    - [element-ios#6839](https://github.com/element-hq/element-ios/issues/6839) (stuck on "syncing" after reopening, 40 comments).
    - [element-x-android#4843](https://github.com/element-hq/element-x-android/issues/4843) (never-ending sync).
  - In 2016-2017 a blank RoomView after unsleeping ([element-web#1035](https://github.com/element-hq/element-web/issues/1035)) and slow
    resync after sleep ([element-web#2425](https://github.com/element-hq/element-web/issues/2425)).
- **Root cause:** several independent failure paths ended the loop or hung it:
  - **Halts on server errors.** The js-sdk "hangs randomly" after a 503 and never
    resumes ([matrix-js-sdk#635](https://github.com/matrix-org/matrix-js-sdk/issues/635)). Hydrogen's sync halted on 429 or 500
    ([hydrogen-web#48](https://github.com/element-hq/hydrogen-web/issues/48)). Element Android got stuck on a progress dialog when the
    initial sync returned an HTML 429 ([element-android#3729](https://github.com/element-hq/element-android/issues/3729)).
  - **Hangs on the server.** Synapse can leave a /sync request open indefinitely
    after an internal error, "until the reverse proxy times out" (1 h)
    ([synapse#16873](https://github.com/element-hq/synapse/issues/16873)). A client without its own deadline hangs as long.
  - **Spins forever on a broken proxy.** Element X didn't check that sliding-sync
    proxy responses were 2xx and spun forever on 404s ([element-x-ios#1701](https://github.com/element-hq/element-x-ios/issues/1701)).
  - **State machine wedges.** The rust-sdk SyncService wedged in `settingUp` and
    stopped reporting while still running ([matrix-rust-sdk#2426](https://github.com/matrix-org/matrix-rust-sdk/issues/2426)).
  - **Storage failure stops sync silently.** On disk full, IndexedDB closes and
    sync stops silently ([element-web#18895](https://github.com/element-hq/element-web/issues/18895)).
  - **Stale connections after sleep.** After sleep the in-flight request is dead,
    but the client waits for its timeout or retries via stale connections. In 2015
    the logs show "Tried to wait 16000 ms but actually waited 76877501 ms"
    ([element-web#544](https://github.com/element-hq/element-web/issues/544)).
- **Triggers:** sleep and wake, network interface changes (WiFi to Ethernet,
  VPN), server 5xx or 429, reverse-proxy misconfiguration, exceptions in response
  processing, disk full, and app backgrounding.
- **Affected:** riot-web 2015 through Element X 2025, js-sdk bots 2018, hydrogen
  2020, element-ios 2022.
- **Fix history:** many local patches (keep-alive pings, restart on foreground,
  an offline mode in 2025, exponential backoff still open in 2026). None of the
  fixes in the corpus adds a watchdog that bounds the age of the last successful
  sync.
- **Invariant:**
  - A single `SyncSupervisor` actor owns the loop. Every request has a client-side
    hard deadline of `timeout + 15 s`.
  - `NSWorkspace.didWakeNotification`, `NWPathMonitor` path changes and
    reachability changes cancel the in-flight long-poll and start a new one
    immediately on a fresh connection.
  - Any thrown error is classified (see N2) and the loop always resumes, with
    capped exponential backoff and jitter.
  - `lastSuccessfulSyncAt` is observable. If it exceeds 2 × timeout + backoff
    while the network path is satisfied, the supervisor restarts the loop and logs
    a `fault`.
  - The same supervisor runs in the app and the agent.
- **Regression test:**
  1. Fault injection via a TCP proxy between Fabric and tuwunel. Accept the
     long-poll and never respond (black-hole) for 10 minutes. Assert Fabric
     abandons it after `timeout + 15 s`, reconnects, and receives a message nio
     sent meanwhile within 20 s.
  2. Simulate wake: post the wake notification while a request is in flight.
     Assert a new request starts within 1 s.
  3. Return a single 503, then 429 with an HTML body, then a malformed JSON body.
     Assert the loop continues each time.

## N2. Error misclassification: local failures shown as "offline", transport failures shown as other errors

- **Severity:** major, frequent. **ARCHITECTURAL** (typed error taxonomy at the
  boundary).
- **Symptom:**
  - A permanent or flashing "offline" banner while online
    ([element-x-android#5567](https://github.com/element-hq/element-x-android/issues/5567), [element-web#32166](https://github.com/element-hq/element-web/issues/32166),
    [element-web#18584](https://github.com/element-hq/element-web/issues/18584), [element-web#23179](https://github.com/element-hq/element-web/issues/23179)).
  - Conversely, no offline banner in airplane mode ([element-x-ios#4786](https://github.com/element-hq/element-x-ios/issues/4786)).
  - "CORS request rejected" shown for timeouts and failed joins
    ([element-web#7526](https://github.com/element-hq/element-web/issues/7526), [element-web#544](https://github.com/element-hq/element-web/issues/544)).
  - A join error masked as a 502 ([element-web#12219](https://github.com/element-hq/element-web/issues/12219)).
  - "We couldn't reach this homeserver" for unrelated failures
    ([element-x-android#4556](https://github.com/element-hq/element-x-android/issues/4556)).
  - "No network" when connecting to a LAN HTTP server
    ([element-android#6721](https://github.com/element-hq/element-android/issues/6721)).
  - "Some of your messages have not been sent" for messages that were sent
    ([element-web#20042](https://github.com/element-hq/element-web/issues/20042)).
- **Root cause:** errors from deserialization, storage and protocol all collapsed
  into one "sync failed" signal, which drove the connectivity UI.
  [matrix-rust-sdk#5883](https://github.com/matrix-org/matrix-rust-sdk/issues/5883) shows it exactly: a store serialization error for a
  custom join rule made the SyncService "enter the offline mode". The proposed fix
  was to only "set it as offline for errors related to not reaching the server".
  rust-sdk also needed more precise errors ([matrix-rust-sdk#2822](https://github.com/matrix-org/matrix-rust-sdk/issues/2822)) and to stop
  showing the indicator before the service had started
  ([matrix-rust-sdk#5914](https://github.com/matrix-org/matrix-rust-sdk/pull/5914)).
- **Triggers:** unknown enum values, storage errors, proxies returning HTML,
  browser or OS-level error masking, and server-specific error bodies.
- **Invariant:** a closed `enum MatrixRequestError` with these cases:
  - `transport(offline | timeout | dns | tls | connectionReset)`
  - `http(status, errcode?, retryAfter?, softLogout?)`
  - `protocol(malformedBody)`
  - `local(storage | bug)`

  Each case has a fixed policy (retry, surface or logout-candidate). The
  connectivity indicator is driven only by `transport` errors and `NWPathMonitor`,
  never by `local` or `protocol` errors, which are reported as faults with
  specific UI.
- **Regression test:**
  1. The proxy returns a valid sync containing an event that Fabric's store fails
     to persist (forced via a test hook). Assert the connectivity state stays
     `online` and a storage fault is surfaced.
  2. Turn the network off: `offline` within 2 s of `NWPathMonitor` reporting
     unsatisfied, or within one request deadline.
  3. The proxy returns a 502 HTML page: the error shows "server error (502)", not
     "offline" or "logged out".

## N3. Retry policy missing for must-succeed work, or tight loops for never-succeed work

- **Severity:** critical (UTDs, permanently broken E2EE to whole servers, battery).
  **ARCHITECTURAL** (durable outbound queue and per-operation policy).
- **Symptom:**
  - To-device messages that got a 500 were never retried, which wedged Olm
    sessions ([element-web#12851](https://github.com/element-hq/element-web/issues/12851), Z-Chronic). This became an epic across all
    platforms ([element-meta#673](https://github.com/element-hq/element-meta/issues/673), [element-android#6689](https://github.com/element-hq/element-android/issues/6689)).
  - Keys weren't resent after a temporary network failure
    ([element-web#18639](https://github.com/element-hq/element-web/issues/18639)).
  - OTK claims to remote servers were abandoned after 10 s and never retried,
    "permanently breaking E2EE to users on those servers" ([element-web#24138](https://github.com/element-hq/element-web/issues/24138),
    S-Critical, Z-Chronic).
  - Joins abandoned on timeout ([element-web#15164](https://github.com/element-hq/element-web/issues/15164), [element-web#8776](https://github.com/element-hq/element-web/issues/8776)).
  - In the other direction: 100% CPU looping on `/keys/query` for dead users on
    every sync, because Synapse stopped populating `failures`
    ([element-web#27867](https://github.com/element-hq/element-web/issues/27867), [synapse#17498](https://github.com/element-hq/synapse/issues/17498)).
  - `/keys/query` 60 times a second in unverified sessions
    ([element-web#27165](https://github.com/element-hq/element-web/issues/27165), fixed by suppressing no-op identity updates in
    [matrix-rust-sdk#3442](https://github.com/matrix-org/matrix-rust-sdk/pull/3442)).
  - Element Web hammered a 3pid invite forever, ignoring
    `retry_after_ms: 255839` ([element-web#30427](https://github.com/element-hq/element-web/issues/30427), [element-web#16753](https://github.com/element-hq/element-web/issues/16753)).
  - Early requests for queued retries: redactions in 2018 ([element-web#5898](https://github.com/element-hq/element-web/issues/5898))
    and messages in 2017 ([riot-android#882](https://github.com/element-hq/riot-android/issues/882), [element-ios#1030](https://github.com/element-hq/element-ios/issues/1030)).
- **Root cause:** each feature decided its own retry behaviour, often "none" or
  "on next sync". There was no shared durable queue with idempotency keys, backoff
  and circuit-breaking. Feedback loops formed when processing a response emitted
  events that triggered the same request again.
- **Triggers:** federation latency, remote server outages, a server changing
  response shape, unverified-identity churn, and long offline periods.
- **Invariant:**
  - All outbound non-sync operations (send, to-device, keys upload, claim and
    query, receipts, account data, membership, redactions) go through a persisted
    `OutboundQueue`.
  - Each entry has an idempotency key (`txnId`), a policy (retry forever with
    backoff, retry N times, or fail fast) and a circuit breaker per remote server
    or user.
  - Background maintenance requests are rate-bounded per target (for example a
    `/keys/query` for a given user at most once per 5 minutes unless their device
    list changes).
  - A request whose response produces no state change must not be re-issued by
    the same trigger.
- **Regression test:**
  1. The proxy fails `PUT /sendToDevice` with 500 three times. Assert Fabric
     retries with the same txnId and the nio device receives the room key once.
  2. The proxy delays `/keys/claim` for a user by 30 s. Assert Fabric waits or
     retries and nio can decrypt.
  3. Idle 10 minutes with a "dead" user (`/keys/query` returns failures or empty
     for them). Assert at most 2 `/keys/query` calls for that user.

## N4. Rate limits handled per call site: 429 ignored, HTML 429, half-finished multi-step operations

- **Severity:** major, frequent. **ARCHITECTURAL** (global HTTP policy).
- **Symptom:**
  - The js-sdk has a "fancy MatrixScheduler" for rate limits, but "we only hook it
    up for sendEvent()" ([element-web#9071](https://github.com/element-hq/element-web/issues/9071), open since 2019).
  - Android likewise handled 429 only for some requests and ignored
    `retry_after_ms` ([element-android#1300](https://github.com/element-hq/element-android/issues/1300), [element-android#462](https://github.com/element-hq/element-android/issues/462)).
  - A 429 when reviewing logins left a blank page ([element-web#18478](https://github.com/element-hq/element-web/issues/18478),
    [element-web#18479](https://github.com/element-hq/element-web/issues/18479)).
  - Private-space creation failed with `M_LIMIT_EXCEEDED`
    ([element-web#23620](https://github.com/element-hq/element-web/issues/23620)).
  - Adding rooms to a space wasn't retried ([element-web#16891](https://github.com/element-hq/element-web/issues/16891)), and
    community-to-space migration didn't account for rate limits
    ([element-web#19252](https://github.com/element-hq/element-web/issues/19252)).
  - Banning across a space silently left users unbanned
    ([element-web#22638](https://github.com/element-hq/element-web/issues/22638)).
  - Rejecting many invites hit limits ([element-web#2686](https://github.com/element-hq/element-web/issues/2686), 2016).
  - Login has no 429 retry in rust-sdk ([matrix-rust-sdk#828](https://github.com/matrix-org/matrix-rust-sdk/issues/828)).
  - Synapse created empty rooms when the join was rate limited
    ([synapse#8309](https://github.com/element-hq/synapse/issues/8309)).
  - Hydrogen stopped sending unsent messages after being rate-limited
    ([hydrogen-web#32](https://github.com/element-hq/hydrogen-web/issues/32)), and later moved to a transparent scheduler for all
    endpoints ([hydrogen-web#106](https://github.com/element-hq/hydrogen-web/issues/106)).
- **Invariant:**
  - The single `HomeserverClient` handles 429 for every request: it parses
    `retry_after_ms` and the `Retry-After` header, tolerates non-JSON 429 bodies,
    schedules a retry no earlier than that, and keeps priority queues
    (interactive > send > background).
  - Multi-step operations are jobs whose steps are re-queued, never dropped (see
    the membership report M11).
- **Regression test:** the proxy returns 429 with `retry_after_ms=2000` for every
  third request (also once as an HTML body). Run a 50-room space creation plus
  message sends. Assert all succeed, no retry fires before its deadline, and
  interactive sends are not starved by background traffic.

## N5. Catch-up after sleep or long offline loses or garbles history

- **Severity:** critical (silent history loss), occasional. **ARCHITECTURAL**
  (gap model and sync-position lifecycle).
- **Symptom:**
  - Messages missing after unsleeping a laptop until refresh
    ([element-web#3375](https://github.com/element-hq/element-web/issues/3375), S-Critical, 2017).
  - About 12 hours of history missing in all rooms after patchy connectivity
    ([element-web#21052](https://github.com/element-hq/element-web/issues/21052)).
  - An "incompatible cache" warning after sleeping mid-sync
    ([element-web#7905](https://github.com/element-hq/element-web/issues/7905)).
  - After a month offline Element X "shows and sends UTDs everywhere"
    ([element-x-ios#1524](https://github.com/element-hq/element-x-ios/issues/1524)).
  - A blank screen at launch because the server expired the sliding-sync session
    after 7 days frozen (`M_UNKNOWN_POS`) ([element-x-android#7692](https://github.com/element-hq/element-x-android/pull/7692), 2026).
  - On resync after offline, senders weren't decryptable ([element-web#2264](https://github.com/element-hq/element-web/issues/2264),
    2016).
  - Catch-up of thousands of updates froze the UI ([element-web#15989](https://github.com/element-hq/element-web/issues/15989)) or
    trickled in for 20-30 s ([element-web#27360](https://github.com/element-hq/element-web/issues/27360)).
- **Root cause:**
  - The js-sdk `SyncAccumulator` did not implement `limited: true`. Clients "are
    supposed to purge their stored timeline in this scenario, to avoid having gaps
    in an otherwise seemingly contiguous timeline. I just completely forgot to
    handle this scenario" (kegsay, comment on [element-web#3375](https://github.com/element-hq/element-web/issues/3375)).
  - Expired sync positions (Synapse deletes unused sliding-sync connections after
    7 days) were not a handled state.
  - After a long gap, device-list and key state are stale (see the
    e2ee reports).
- **Triggers:** sleep longer than the server's timeline limit, long offline
  periods, process frozen by the OS, server-side connection expiry, and a
  connection reset losing device-list deltas ([matrix-rust-sdk#3959](https://github.com/matrix-org/matrix-rust-sdk/issues/3959)).
- **Invariant:**
  - A `limited` timeline always creates an explicit gap record carrying
    `prev_batch`. The timeline UI shows "load missing messages" and paginates
    through it on demand.
  - Cached events are never concatenated across a gap.
  - `M_UNKNOWN_POS` or an invalid `since` (`M_UNKNOWN`/400 on the since token)
    transitions to "re-sync from scratch while keeping the store". The rendered
    UI stays, and device lists are marked for full refresh.
  - Catch-up is applied in bounded batches, with UI publishes coalesced.
- **Regression test:**
  1. tuwunel: Fabric syncs, then the proxy blocks it. nio sends 500 messages to
     room R (above the filter timeline limit).
  2. Unblock. Assert Fabric shows the latest messages, a gap marker, and
     paginating fills all 500 in order with no duplicates.
  3. Fault injection: the proxy answers the next sync with `M_UNKNOWN_POS` (SSS
     mode) or `400 M_UNKNOWN` on `since` (v2). Fabric recovers without clearing
     the room list.
  4. The suspend variant: SIGSTOP Fabric for 2 minutes during an incremental
     sync's processing, then SIGCONT. The state must be consistent.

## N6. Initial or large syncs over slow, metered or captive links never complete

- **Severity:** major, occasional (mobile tethering, trains, big accounts).
  **ARCHITECTURAL** (timeouts, resumable initial sync).
- **Symptom:**
  - "Initial sync may never complete if you have insufficient bandwidth to download
    the response before JS SDK knifes it". It took about 10 minutes on 3G because
    the client kept aborting mid-download ([element-web#2737](https://github.com/element-hq/element-web/issues/2737), 2016).
  - Broken sync and timeouts on slow connections ([element-web#2825](https://github.com/element-hq/element-web/issues/2825)).
  - A slow initial sync times out with an HTTP 504 ([element-ios#734](https://github.com/element-hq/element-ios/issues/734)).
  - Logging in took 2-3 hours ([element-android#1164](https://github.com/element-hq/element-android/issues/1164)).
  - "cannot login with large account" ([riot-android#1530](https://github.com/element-hq/riot-android/issues/1530)).
  - Sync doesn't happen on a slow or metered captive network
    ([element-x-android#1841](https://github.com/element-hq/element-x-android/issues/1841)).
  - A 5 s `/versions` timeout blocks login ([element-web#32718](https://github.com/element-hq/element-web/issues/32718)).
  - Joining large rooms "never succeeds" ([element-web#6619](https://github.com/element-hq/element-web/issues/6619)).
- **Root cause:** one total-request timeout was applied regardless of whether
  bytes were flowing. The initial sync was a single huge non-resumable response.
  Proxies cut long requests at 60 s.
- **Invariant:**
  - Timeouts are split into connect, time-to-first-byte (`timeout` + grace) and
    idle-read. Total duration is unbounded while bytes flow.
  - The initial sync uses a filter with lazy-loaded members and a small timeline
    limit, persists progress, and becomes incremental immediately.
  - 504 or 524 on initial sync is retried with backoff (servers keep computing,
    and a retry often hits a cache).
- **Regression test:** a bandwidth-throttling proxy (64 kbit/s) for an initial
  sync of an account with 200 rooms, plus a proxy that returns 504 for the first
  initial-sync attempt. Assert completion with no request aborted while receiving
  data, and that the room list appears progressively.

## N7. Busy loops, frequent wakeups and battery drain from reconnect or retry logic

- **Severity:** major (Fabric's agent must be "near-zero CPU while idle").
  **ARCHITECTURAL** (idle budget).
- **Symptom:**
  - "Big battery drain after incoming call: infinite sync loop every 2-3 seconds",
    with the server log showing about 11,000 syncs a day from one device
    ([element-android#2163](https://github.com/element-hq/element-android/issues/2163)).
  - Element Web at 100% CPU looping on `/keys/query` ([element-web#27867](https://github.com/element-hq/element-web/issues/27867)) or
    60 requests a second ([element-web#27165](https://github.com/element-hq/element-web/issues/27165)).
  - The RoomView "completely reloads every few seconds when offline"
    ([element-web#29072](https://github.com/element-hq/element-web/issues/29072), fixed by not reloading on the connectivity check in
    [element-web#29243](https://github.com/element-hq/element-web/pull/29243)).
  - Laggy after loss of internet ([element-web#24346](https://github.com/element-hq/element-web/issues/24346)).
  - Polling during registration got users firewall-banned by homeservers
    ([element-web#31628](https://github.com/element-hq/element-web/issues/31628)).
  - iOS hit `generate_204` every 60 s as a connectivity probe
    ([element-ios#3190](https://github.com/element-hq/element-ios/issues/3190), a privacy complaint as well).
  - The app blocked system suspend ([element-web#6814](https://github.com/element-hq/element-web/issues/6814)).
  - Mandatory cross-process locks caused "lots of writes" and battery cost
    ([matrix-rust-sdk#6105](https://github.com/matrix-org/matrix-rust-sdk/issues/6105)).
  - Client presence updates caused a "presence change storm" on the server
    ([synapse#16843](https://github.com/element-hq/synapse/issues/16843)).
- **Root cause:**
  - Error handling that immediately retries with `timeout=0`.
  - Reconnect loops not tied to path changes.
  - UI components reacting to connectivity checks.
  - Lock leases renewed by polling.
- **Invariant:**
  - In steady state with no inbound traffic, each Fabric process has at most one
    in-flight long-poll (`timeout=30000` or more).
  - There are no timers firing more often than once a minute, and no reachability
    probes to third parties.
  - Backoff floors are at least 1 s and grow to at least 60 s.
  - Leases are renewed at most once per lease/3 and only while working.
- **Regression test:**
  1. Run Fabric app and agent idle for 10 minutes against tuwunel. Through the
     proxy, count requests (expected: about 20 long-polls per process, nothing
     else) and measure CPU (`proc_pid_rusage`, under 1% average for the agent).
  2. Repeat with the network down: request attempts must follow backoff (at most
     about 15 in 10 minutes).
  3. Repeat with a server returning 500 to every sync: same bound.

## N8. Offline send queue loses, duplicates, reorders or mis-reports messages

- **Severity:** critical (lost messages), occasional. **ARCHITECTURAL** (durable
  per-room serial queue). Overlaps the message-sending domain. Included because
  the trigger is network state.
- **Symptom:**
  - "Sending a message when offline may silently lose the message"
    ([element-x-ios#1726](https://github.com/element-hq/element-x-ios/issues/1726), S-Critical, 2023-2024).
  - Unsent messages not persisted as promised ([element-web#7177](https://github.com/element-hq/element-web/issues/7177), 2018).
  - "Some of your messages have not been sent" for delivered messages
    ([element-web#20042](https://github.com/element-hq/element-web/issues/20042)).
  - Resend sent in order 4, 2, 3, 1 ([element-web#18942](https://github.com/element-hq/element-web/issues/18942), Z-Chronic).
  - Messages queued while the server was down later arrived undecryptable
    ([element-android#7499](https://github.com/element-hq/element-android/issues/7499), [element-android#8245](https://github.com/element-hq/element-android/issues/8245), 12 reactions).
  - Failed messages and the retry UI get stuck ([element-ios#6344](https://github.com/element-hq/element-ios/issues/6344)), and "some
    of your messages have not been sent" persisted ([element-web#33479](https://github.com/element-hq/element-web/issues/33479)).
- **Root cause:**
  - Queues were in-memory or per-view.
  - Failures didn't block later messages.
  - "Outcome unknown" (a timeout after the server accepted) was treated as failure
    without txnId reconciliation.
  - Encryption happened at queue time with stale sessions or device lists.
- **Invariant:**
  - The per-room send queue is persisted before the UI shows the local echo, and
    sends are strictly serial per room. A failed head blocks the rest until the
    user retries or discards.
  - Each item keeps one txnId for its lifetime. Encryption happens at transmit
    time (fresh device list and session).
  - Remote echoes match on `transaction_id` to resolve unknown outcomes.
- **Regression test:**
  1. The proxy black-holes `/send`. Fabric sends 4 messages, quit and relaunch,
     unblock. nio receives them exactly once in order 1-4, all decryptable.
  2. The proxy forwards `/send` to tuwunel but drops the response (timeout).
     Fabric must not create a duplicate (same txnId retried, and the server
     dedups).

## N9. Probes and parallel connections with server-side side effects (two consumers of one device's stream)

- **Severity:** critical (lost to-device messages, so UTDs), occasional.
  **ARCHITECTURAL** (process model: one sync owner per device).
- **Symptom:**
  - Element Web made a GET to the sliding-sync proxy endpoint at startup as a
    feature check. That made the proxy start polling Synapse with the user's
    token, consuming to-device messages, so they were lost to the real client
    ([element-web#27426](https://github.com/element-hq/element-web/issues/27426), S-Critical; fixed by using `OPTIONS` in
    [matrix-react-sdk#12492](https://github.com/matrix-org/matrix-react-sdk/pull/12492)).
  - In Element X, the main app and the NSE both performed "encryption syncs"
    despite a cross-process lock ([matrix-rust-sdk#3313](https://github.com/matrix-org/matrix-rust-sdk/issues/3313)).
  - The two sliding-sync connections had to be decoupled
    ([matrix-rust-sdk#2362](https://github.com/matrix-org/matrix-rust-sdk/pull/2362), [matrix-rust-sdk#2382](https://github.com/matrix-org/matrix-rust-sdk/issues/2382)).
  - Resetting a connection lost device-list updates under SSS
    ([matrix-rust-sdk#3959](https://github.com/matrix-org/matrix-rust-sdk/issues/3959)).
- **Relevance to Fabric:** the app and the agent must hand over sync ownership.
  Two concurrent `/sync` loops on the same access token and device lose or split
  to-device delivery.
- **Invariant:**
  - Exactly one process consumes the device's sync stream (to-device and
    device lists) at any time, guaranteed by the fenced ownership lease described
    in REQUIREMENTS.md.
  - Capability detection uses only `GET /versions`, `/capabilities` and
    `OPTIONS`.
  - On ownership handover the new owner starts from the persisted `since` token
    committed by the previous owner.
- **Regression test:**
  1. Start the agent (sync owner). Start the app. Through the proxy, assert there
     is never more than one `/sync` with `to_device` in flight for the device, and
     that nio-sent room keys arrive exactly once across 20 handovers (app
     quit/relaunch, agent SIGKILL).
  2. Assert no sync-like request is made by the non-owner.

## N10. Startup and login blocked on network reachability or third-party hosts

- **Severity:** major, frequent offline and in censored networks.
  **ARCHITECTURAL** (launch sequencing).
- **Symptom:**
  - Desktop hangs 20-40 s or fails to start if element.io is unreachable, even
    with a custom homeserver ([element-desktop#2755](https://github.com/element-hq/element-desktop/issues/2755)). Fail-fast was already a
    problem in 2019 ([element-web#9828](https://github.com/element-hq/element-web/issues/9828)).
  - Stuck on the loading screen ([element-desktop#2080](https://github.com/element-hq/element-desktop/issues/2080)) or "Your Element is
    misconfigured" ([element-desktop#1886](https://github.com/element-hq/element-desktop/issues/1886)).
  - Building the SyncService fails if `/versions` fails ([matrix-rust-sdk#5845](https://github.com/matrix-org/matrix-rust-sdk/issues/5845)).
  - The OIDC refresher needed the network at init ([element-web#31229](https://github.com/element-hq/element-web/issues/31229)).
  - Opening a room from the list blocked on the network ([element-x-ios#3772](https://github.com/element-hq/element-x-ios/issues/3772)).
  - An empty loading list in airplane mode ([element-x-ios#1257](https://github.com/element-hq/element-x-ios/issues/1257)).
- **Invariant:**
  - The launch path performs zero blocking network I/O. UI is rendered from the
    store, network components start asynchronously, and capability probes have
    cached results with a TTL.
  - No dependency on any vendor host.
- **Regression test:** a DNS sinkhole for everything except tuwunel, then
  everything including tuwunel. The time from launch to an interactive room list
  is under 500 ms in both cases.

## N11. Network environment variance: proxies, TLS/ALPN, captive portals, VPN switches, LAN HTTP

- **Severity:** major, occasional. Local (use platform networking correctly).
- **Symptom:**
  - An Electron update broke corporate proxy settings ([element-web#8229](https://github.com/element-hq/element-web/issues/8229)).
  - No SOCKS/HTTP proxy support ([element-android#488](https://github.com/element-hq/element-android/issues/488)).
  - Desktop not proxying some calls ([element-web#32001](https://github.com/element-hq/element-web/issues/32001)).
  - Not all requests use ALPN correctly ([element-x-android#6728](https://github.com/element-hq/element-x-android/issues/6728)).
  - TLS "Handshake failed" ([riot-android#2621](https://github.com/element-hq/riot-android/issues/2621)).
  - CORS errors on desktop ([element-web#18248](https://github.com/element-hq/element-web/issues/18248)).
  - A captive or metered network prevents sync ([element-x-android#1841](https://github.com/element-hq/element-x-android/issues/1841)).
  - VPN switch or hibernation logouts ([element-web#32036](https://github.com/element-hq/element-web/issues/32036)).
  - A local HTTP server reported as "No network" ([element-android#6721](https://github.com/element-hq/element-android/issues/6721)).
  - Can't log in to a personal server on a new OS version
    ([element-x-android#7073](https://github.com/element-hq/element-x-android/issues/7073)).
- **Invariant:**
  - All traffic uses `URLSession` with the system proxy configuration (PAC, HTTP,
    SOCKS) and default TLS evaluation.
  - Path changes trigger reconnect (N1).
  - Plain `http://` is allowed only for loopback and private ranges, with an
    explicit warning.
  - Errors carry the underlying `URLError` code for diagnostics.
- **Regression test:**
  1. Run the integration suite through a local HTTP CONNECT proxy configured as
     the system proxy for the test process. All pass.
  2. Switch the proxy mid-sync (simulating a VPN): Fabric reconnects within one
     deadline.
  3. tuwunel on `http://127.0.0.1`: login works with the warning.

## N12. Server-side delivery failures a client must detect and survive

- **Severity:** major, occasional. Mostly local resilience, but shapes queue and
  retry design.
- **Symptom:**
  - Synapse: a long queue of to-device messages blocked outgoing federation
    ([synapse#17035](https://github.com/element-hq/synapse/issues/17035), S-Critical).
  - It dropped received federated to-device messages when it couldn't reach
    workers ([synapse#17117](https://github.com/element-hq/synapse/issues/17117)).
  - A large batch of to-device messages was dropped ([synapse#19795](https://github.com/element-hq/synapse/issues/19795)).
  - `/keys/query` stopped returning `failures` ([synapse#17498](https://github.com/element-hq/synapse/issues/17498)).
  - Joins failed with 500 ([synapse#19233](https://github.com/element-hq/synapse/issues/19233), [element-web#30842](https://github.com/element-hq/element-web/issues/30842)).
  - After a server upgrade, messages didn't leave or arrive
    ([synapse#17274](https://github.com/element-hq/synapse/issues/17274)).
  - Federation outages caused UTDs ([element-web#20670](https://github.com/element-hq/element-web/issues/20670)).
  - A 507 or bad gateway after a web upgrade ([element-web#29729](https://github.com/element-hq/element-web/issues/29729)).
- **Invariant:**
  - The client tolerates missing optional fields and dropped or delayed to-device
    messages. Key requests and re-shares are bounded and idempotent.
  - Persistent server errors for an operation surface after a threshold, without
    infinite retries.
  - Every request, response status and timing is logged (without secrets) via
    `os.Logger` at debug, with signposts, so a server fault can be distinguished
    from a client fault after the fact.
- **Regression test:**
  1. The proxy drops 10% of to-device events from Fabric's sync responses. Over
     200 encrypted messages from nio, Fabric eventually decrypts at least 99%
     via key requests or backups within bounded request counts.
  2. The proxy omits `failures` from `/keys/query`: no request loop (see N3).
