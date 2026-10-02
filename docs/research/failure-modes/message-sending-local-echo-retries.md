# Message sending, local echo and retries: failure modes

Domain: message-sending-local-echo-retries. Group: sync-timeline.

This report covers everything between the user pressing send and the event being durably on the server and reconciled in the timeline: the outgoing queue, local echo, transaction IDs, retries, ordering, failure visibility, dependent operations (edits, reactions, redactions on pending events), media uploads and the coupling with encryption.

## Overview

The digest matched 1,342 complaint items.

By repo: element-web 365, matrix-rust-sdk 178, element-ios 136, element-x-ios 134, element-android 101, synapse 81, matrix-js-sdk 81, element-x-android 46, matrix-react-sdk 42, matrix-ios-sdk 40, riot-android 32, hydrogen-web 29, element-meta 25, element-desktop 14, element-call 11, sliding-sync 11, matrix-authentication-service 10, sydent 3, sygnal 2, matrix-rust-components-swift 1.

By year: 2015 12, 2016 66, 2017 82, 2018 51, 2019 110, 2020 113, 2021 132, 2022 159, 2023 202, 2024 161, 2025 114, 2026 140.

How it evolved:

- 2016 to 2018: Element Web and Element iOS already had every class of bug in this report: duplicate grey and black echoes, unsent messages not surviving a restart, resend producing duplicates because retries used new transaction IDs, the unsent banner vanishing after a gappy sync, ordering breaking while sync was stuck.
- 2019 to 2022: Element Android (Realm) and Element Web (IndexedDB) fixed local echo reconciliation and transaction ID persistence one symptom at a time; resend ordering bugs were labelled Z-Chronic.
- 2023 to 2024: Element X shipped without a persistent send queue. Local echoes lived in the in-memory timeline and vanished when the timeline was recreated; messages were "lost forever". The Rust SDK then built a persistent send queue (2024) with dependent requests, wedging and media.
- 2024 to 2026: the send queue's own policy decisions recurred as bugs: skipping a failed head-of-queue message so later messages overtook it (fixed August 2026), misclassifying an HTML 520 as permanent, hand-built JSON for cached redactions (open September 2026).

The constant root causes: the outgoing message was not a durable, ordered, idempotent record from the first millisecond; the local echo's identity was not a distinct type reconciled by `event_id` as well as transaction ID; and encryption prerequisites ran on the same path as the user-visible send.

Failure modes are ordered by severity times frequency.

---

## 1. Outgoing messages not durable from the moment of send

Symptom. Messages typed while offline or on bad connectivity disappear: after navigating away and back, after the room scrolls out of the sliding sync window, after a restart, or after a race with an unverified-device error. "App should never lose msgs."

Root cause. The pending message existed only in memory, usually inside the timeline object of an open room:

- Element Web 2018: "Riot doesn't persist non-sent messages (as it says it does)": the banner promised they would be sent when the server came back, but they were gone after a restart (element-web#7177, Z-Chronic).
- Element X 2023: "Sending a message when offline may silently lose the message" (element-x-ios#1726, S-Critical). Root cause from the discussion: unsubscribing a room when leaving it regenerated the timeline on resubscribe "without the unsent items"; local echoes "are just cached in the timeline, but not stored persistently" (matrix-rust-sdk#3152). Element X also lost local echoes when returning to the room list (element-x-ios#3186), had messages vanish with no local or remote echo (element-x-ios#3367, #3780), and lost the first of two messages sent quickly in a room with an unverified device (element-x-ios#3473, S-Critical).
- The Rust SDK added a persistent send queue in 2024 (matrix-rust-sdk#3361, #3592) and persisted the failure reason (matrix-rust-sdk#4137); before that it had to special-case keeping local echoes when clearing the timeline (matrix-rust-sdk#2355).
- Element Web: a storage quota error made the composer refuse to send with no feedback (element-web#20422, S-Critical); new-DM flows threw away the message (element-web#27975, S-Critical).

Triggers. Offline send then navigation; app kill or crash before the network request; timeline recreation; quota or disk errors; send-policy errors raised before persistence.

Affected. element-web 2016 to 2024, Element X 2023 to 2025, matrix-rust-sdk 2023 to 2024.

Fix history. Element X moved to a persistent queue a year after launch; that was a redesign. Element Web never moved pending events out of its in-memory timeline set model.

Evidence:
- https://github.com/element-hq/element-web/issues/7177
- https://github.com/element-hq/element-x-ios/issues/1726
- https://github.com/matrix-org/matrix-rust-sdk/issues/3152
- https://github.com/matrix-org/matrix-rust-sdk/issues/3361
- https://github.com/matrix-org/matrix-rust-sdk/pull/3592
- https://github.com/element-hq/element-x-ios/issues/3186
- https://github.com/element-hq/element-x-ios/issues/3473
- https://github.com/element-hq/element-x-ios/issues/3367
- https://github.com/element-hq/element-web/issues/27975

Classification: ARCHITECTURAL (persistence model).

Invariant. Pressing send performs exactly one synchronous action before any UI feedback: insert an outgoing record (room, transaction ID, content, relation, creation order, state = queued) into SQLite in a committed transaction. Everything else (local echo rendering, encryption, upload, network) reads from that record. No view, timeline or subscription change can delete it; only success (remote echo or event ID confirmed), or explicit user cancel, removes it from the queue.

Regression test (killed process). Fabric offline (proxy drops traffic). Send three messages, navigate away and back, then SIGKILL Fabric. Restart with network restored. Assert all three are delivered to nio exactly once, in order, and are shown as sending until confirmed.

---

## 2. Sent but not yet echoed: reconciliation only by remote echo with transaction ID

Symptom. A message "stuck to the bottom of a room" for a week (element-android#516, +34); a sent message's grey local echo shown alongside the remote echo (duplicate); a local echo disappearing briefly after `/send` returns; local echoes sticking at the end of the timeline after a gappy sync.

Root cause. Clients removed the local echo only when a remote echo carrying `unsigned.transaction_id` arrived in `/sync`. That fails when:

- The remote echo falls inside a gap (limited sync) and is never delivered live. Element Android's analysis: 10 messages queued offline, 3 sent during a brief connection, connection drops, 15 other events arrive, the next limited sync omits those 3, "our events will stuck in the device" (element-android#4928, fixing #516; riot-android#3511).
- The server omits `transaction_id`: the sliding sync proxy could not always attach it when the sender's poller lagged (sliding-sync#3), so the Rust SDK had to match remote echoes heuristically (matrix-rust-sdk#1260); Element X showed 1 in 100 messages with both echoes (element-x-ios#939).
- The send queue removed the item on `/send` success before the remote echo arrived, so it disappeared briefly (matrix-rust-sdk#3941).
- Element Web 2017 duplicate grey echoes (element-web#3281); stuck at end on gappy sync (element-web#15880); duplicates in timeline (element-web#21266).

Triggers. Flaky networks, limited syncs right after sending, proxies, slow `/sync` relative to `/send`, guest accounts (element-web#13706).

Affected. element-web 2017 to 2022, riot-android 2020, element-android 2019 to 2022, sliding-sync proxy 2022 to 2023, matrix-rust-sdk and Element X 2022 to 2024.

Evidence:
- https://github.com/element-hq/element-android/issues/516
- https://github.com/element-hq/element-android/pull/4928
- https://github.com/matrix-org/sliding-sync/issues/3
- https://github.com/matrix-org/matrix-rust-sdk/pull/1260
- https://github.com/element-hq/element-x-ios/issues/939
- https://github.com/matrix-org/matrix-rust-sdk/issues/3941
- https://github.com/element-hq/element-web/issues/3281
- https://github.com/element-hq/element-web/issues/15880
- https://github.com/element-hq/riot-android/issues/3511

Classification: ARCHITECTURAL (identity reconciliation).

Invariant. An outgoing item has a `TransactionID` identity for life. The `event_id` returned by `/send` is stored on the outgoing record in the same transaction that marks it sent. Reconciliation matches a remote event to the local item by `event_id` first and `transaction_id` second, from any source (sync, pagination, `/event`, `/context`). Until matched, a sent item stays visible as "sent" at its local position; if its event later appears via pagination it moves there, keeping its identity.

Regression test (proxy). Fabric sends M1; proxy lets `/send` succeed but strips M1 from the next sync by returning a limited sync starting after M1 (nio sends 30 messages concurrently). Assert Fabric shows M1 exactly once, as sent, and after back-pagination M1 sits in its server position with no duplicate. Second case: proxy strips `transaction_id` from all remote echoes; assert no duplicates.

---

## 3. Order of queued messages violated on failure or retry

Symptom. Messages delivered in the order 4, 2, 3, 1 after hitting resend; the second of two messages sends while the first fails; resent messages jump above older messages; a text message overtakes a large photo sent before it.

Root cause. Sends were issued concurrently or the queue skipped a failed head-of-line item:

- Element Web 2016: messages not queued while sync was stuck, breaking order (element-web#639); 2021: "hitting 'resend' on queued messages can still send in the wrong order" (element-web#18942, Z-Chronic); 2022: sending two messages with the first failing still sends the second (element-web#22885, Z-Chronic); 2025: out of order again on bad connectivity (element-web#29677).
- Hydrogen 2020: out of order after rate limiting (hydrogen-web#37).
- Rust SDK 2024: permanent errors were "wedged" and skipped so later events went first, against user expectation (matrix-rust-sdk#3539, then matrix-rust-sdk#4389); in August 2026, dogfooding during a matrix.org blip, a Cloudflare 520 was classified unrecoverable, wedged, and messages behind it went out first and the failed one was never retried (matrix-rust-sdk#6843: "a wedged request now blocks the room's send queue").
- Element X: resent messages out of order after coming back online (element-x-android#1881, matrix-rust-sdk#3287), media and text out of order (element-x-android#6777, 2026), order changing over time when sending quickly (element-x-ios#5286, 2026).
- Element iOS: replies sent from push notifications appear before the messages they reply to (element-ios#5456).

Triggers. Flaky networks, rate limits, server 5xx, media plus text, resend of a subset, multiple processes sending.

Affected. element-web 2016 to 2025, hydrogen-web 2020, element-ios 2022, Element X 2023 to 2026, matrix-rust-sdk 2024 to 2026.

Fix history and recurrence. Ten years, four codebases, reintroduced by each policy choice. The final Rust behaviour (head-of-line blocking per room) is what Element Web users had asked for in 2021.

Evidence:
- https://github.com/element-hq/element-web/issues/639
- https://github.com/element-hq/element-web/issues/18942
- https://github.com/element-hq/element-web/issues/22885
- https://github.com/matrix-org/matrix-rust-sdk/issues/4389
- https://github.com/matrix-org/matrix-rust-sdk/pull/6843
- https://github.com/element-hq/element-x-android/issues/1881
- https://github.com/element-hq/element-x-android/issues/6777
- https://github.com/element-hq/element-web/issues/29677
- https://github.com/element-hq/element-ios/issues/5456

Classification: ARCHITECTURAL (queue semantics).

Invariant. Each room has one ordered outgoing queue processed strictly head first, one request in flight at a time. A failed head item blocks the queue until it succeeds, is retried, or is removed by the user; there is no "skip". Media uploads are a prerequisite step of their item and keep its position (text sent after a photo waits for the photo, with progress shown). Display order of pending items equals queue order.

Regression test (fault injection). Proxy fails `/send` for the first of five messages with 503 three times, then with an HTML 520, then succeeds. Assert nio receives messages 1..5 in order, none before 1. Second: photo (5 MB, throttled upload) then text; assert order photo, text.

---

## 4. Retries that are not idempotent: duplicate messages

Symptom. Messages sent twice or three times after "resend all" or after timeouts on overloaded servers; duplicate voice messages; multiple edits after tapping a button that showed no feedback (which got a user automatically banned).

Root cause. Retries generated a new transaction ID, or the UI let one intent create several queue items:

- Element iOS 2016: "It looks like we don't use the same transaction ID when retrying a message after timeouts" (element-ios#512); fixed in 2018 by using the local event ID as the transaction ID (matrix-ios-sdk#458); "resend all" still produced triplicates (element-ios#2751).
- js-sdk 2021 persisted the transaction ID "to ensure idempotency" (matrix-js-sdk#1663).
- Element Android reused the verification `transaction_id` as the HTTP `txnId`, so Conduit, which correctly dedups by txnId, dropped most to-device requests (element-android#3589, fixed with element-android#3711).
- Element Web: messages sent twice (element-web#17541), voice message resent multiple times (element-web#19965), Enter pressed several times sends duplicates (element-web#24249), file uploads timing out with no retry so users re-uploaded and duplicated (element-web#21343).
- Element X iOS: UI blocked 30 s on send, so repeated taps sent duplicates (element-x-ios#151); edit confirm with no visible effect, tapped repeatedly, triggered an automated ban in Matrix HQ (element-x-ios#5636, 2026).
- Element Android: first message sent twice, then send button broken (element-android#4930).

Triggers. Timeouts where the server did process the request, reverse proxies returning 5xx after forwarding, app restarts mid-request, impatient users, multiple processes.

Affected. element-ios 2016 to 2019, riot-android 2017 to 2018, element-web 2020 to 2023, element-android 2021 to 2022, Element X iOS 2022 to 2026.

Evidence:
- https://github.com/element-hq/element-ios/issues/512
- https://github.com/matrix-org/matrix-ios-sdk/pull/458
- https://github.com/matrix-org/matrix-js-sdk/pull/1663
- https://github.com/element-hq/element-android/issues/3589
- https://github.com/element-hq/element-android/pull/3711
- https://github.com/element-hq/element-web/issues/19965
- https://github.com/element-hq/element-x-ios/issues/151
- https://github.com/element-hq/element-x-ios/issues/5636
- https://github.com/element-hq/element-ios/issues/2751

Classification: ARCHITECTURAL (idempotency model).

Invariant. A transaction ID is generated once, when the outgoing record is created, persisted with it, and reused for every retry of that record across restarts (including the encrypted payload: retries resend the same ciphertext). A distinct, fresh transaction ID is used for every distinct request (never reused across different messages or protocol-level IDs). User actions are deduplicated at intent level: a send or edit control is disabled for the record while it is being enqueued, and the local echo appears within one frame so users never need to tap twice.

Regression test (fault injection, response lost). Proxy forwards `/send` to tuwunel but drops the response, three times. Assert nio sees exactly one event, Fabric reconciles it, and all four requests used the same txnId. Then restart Fabric between attempts; same assertions.

---

## 5. Encryption prerequisites block or wedge sending

Symptom. "Encrypting your message..." for 30 to 120 seconds or for 15 minutes and more; all encrypted sending wedged after sending during startup; messages stuck sending in one room while others work; whole client unable to send in any encrypted room until restart.

Root cause. The send path waited synchronously on device-list queries, one-time-key claims and Olm session setup for every member, with no timeout isolation and fragile error handling:

- Legacy js-sdk crypto took about 60 ms per device, 80 seconds in a room with 1,288 devices (element-web#15476, Z-Chronic; analysis in element-web#24153).
- `ensureOlmSessionsForDevices` "looks robust, but it's also really quite complex and it's hard to be certain that it is robust" and could hang completely (element-web#24612); fixed only by replacing the crypto stack.
- Sending during startup silently failed setting up the Megolm session and wedged all later sharing (element-web#16194).
- OTK claims to remote servers abandoned after 10 s and never retried, permanently breaking E2EE to those servers (element-web#24138, S-Critical, Z-Chronic).
- Element X: stuck sending, likely on `/keys/query` to a dead server (element-x-ios#1353, S-Critical); globally or per room (element-x-ios#875); one room stuck (element-x-android#4560, 2025). Element Web on the Rust stack: "ED got stuck unable to send any msgs in any rooms" (element-web#27663, 2024); several seconds per message (element-web#26355).

Triggers. Large rooms, remote servers down, many device-list changes, startup while the initial key query is running, offline periods.

Affected. element-web 2020 to 2024, Element X 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/15476
- https://github.com/element-hq/element-web/issues/24153
- https://github.com/element-hq/element-web/issues/24612
- https://github.com/element-hq/element-web/issues/16194
- https://github.com/element-hq/element-web/issues/24138
- https://github.com/element-hq/element-x-ios/issues/1353
- https://github.com/element-hq/element-x-android/issues/4560
- https://github.com/element-hq/element-web/issues/27663

Classification: ARCHITECTURAL (concurrency model of the send pipeline).

Invariant. The user-visible local echo never waits on crypto. The per-room send worker performs prerequisites (key query, claim, session share) as separately timed, retried and cancellable steps; a slow or unreachable remote server affects only recipients on that server (those devices are skipped for this session and retried later, with the gap recorded), never the whole room or other rooms. Prerequisite state is persisted, so a restart resumes rather than restarts.

Regression test (fault injection). Encrypted room with Fabric, nio user on tuwunel, and a second user whose homeserver is unreachable (simulated by a proxy blackholing `/keys/claim` for that user's devices; a single-server test can fake a remote by injecting devices for a user whose keys never return). Assert Fabric's message reaches the nio user within a few seconds, and the stuck recipient is retried later. Also send 10 messages during the first 2 seconds after login; all must deliver.

---

## 6. Failed sends are hard to see and easy to forget

Symptom. A message silently not sent for six hours; "Some of your messages have not been sent" with no way to see which; the unsent banner disappearing after a gappy sync; no indication in the room list; generic "failed" with no reason; a message shown as sent (ticks) that had not been.

Root cause. Send failure was a transient UI state of a timeline row, not a queryable, persistent property of the room:

- Element Web: unsent banner disappears after a gappy sync (element-web#1145, 2016); need an indicator in the room list (element-web#1351, 2016); "Some of your messages have not been sent" but none to be found (element-web#19675), on every launch (element-web#17589), no way to see unsent messages (element-web#21615); "event too large" replaced by a generic error and a useless retry button (element-web#17663); claimed e2ee messages sent when they had not (element-web#21992); key-sharing failures swallowed (element-web#23792); sending broken without error (element-web#28127).
- Element X: room list does not show stuck unsent messages (element-x-ios#3698), "way too hard to spot when events fail to send" (element-x-ios#4048, "WE HAVE TO TELL USERS CLEARLY AND LOUDLY"), still open for unverified-device failures (element-x-ios#4815, 2025); outright refusal to send with no retry (element-x-ios#3287); oversized media with no error, possibly re-uploading forever (element-x-ios#4034).

Triggers. Leaving the room before the failure, send-policy errors (unverified devices, policy servers, quotas), oversized events, gappy syncs.

Affected. element-web 2016 to 2024, Element X 2024 to 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/1145
- https://github.com/element-hq/element-web/issues/1351
- https://github.com/element-hq/element-web/issues/21615
- https://github.com/element-hq/element-web/issues/17663
- https://github.com/element-hq/element-web/issues/21992
- https://github.com/element-hq/element-x-ios/issues/3698
- https://github.com/element-hq/element-x-ios/issues/4048
- https://github.com/element-hq/element-x-ios/issues/4815
- https://github.com/element-hq/element-x-ios/issues/4034

Classification: ARCHITECTURAL (data model). Failure state must be data, not view state.

Invariant. Every outgoing record has a typed state (queued, uploading(progress), encrypting, sending, sent(eventID), failed(reason)) with a typed, persisted reason (network, rate limited, too large, unverified devices, forbidden, server error with code). The room summary exposes "has failed outgoing" from the store, shown in the room list and the Dock badge; the app shows a global affordance listing all failed items across rooms. "Sent" is shown only after the server returned an event ID.

Regression test. Proxy returns 413 `M_TOO_LARGE` for one send and 403 for another in a different room; Fabric navigates to the room list. Assert both rooms show a failed indicator, the reasons are distinct and specific, retry is not offered for the 413, and restarting Fabric preserves both.

---

## 7. Wrong retry policy per error class

Symptom. A Cloudflare 520 with an HTML body treated as permanent, wedging the queue; 429s not retried (or retried immediately); a 100 MB upload retried forever; sending stuck after a 429 because the worker gave up.

Root cause. Retry decisions were made ad hoc at each call site and often depended on parsing the error body: Element Android's send worker got stuck on `M_LIMIT_EXCEEDED` (element-android#462, 2019) and later had to stop auto-retrying when the delay was long (element-android#4995); the Rust SDK classified errors by reusing HTTP client retry logic (matrix-rust-sdk#3539) and got 520 wrong (matrix-rust-sdk#6843); Element X added 429 retries only in 2026 (element-x-ios#5022, element-x-android#6119); Element Web had no queued retry for redactions on `M_LIMIT_EXCEEDED` (element-web#5898, 2018).

Triggers. Proxies and CDNs in front of homeservers, rate limits on redactions and room operations, size limits, server restarts.

Affected. element-android 2019 to 2022, element-web 2018, matrix-rust-sdk 2024 to 2026, Element X 2026.

Evidence:
- https://github.com/element-hq/element-android/issues/462
- https://github.com/element-hq/element-android/pull/4995
- https://github.com/matrix-org/matrix-rust-sdk/pull/3539
- https://github.com/matrix-org/matrix-rust-sdk/pull/6843
- https://github.com/element-hq/element-x-ios/pull/5022
- https://github.com/element-hq/element-x-android/pull/6119
- https://github.com/element-hq/element-web/issues/5898

Classification: local, but must be centralized (one classifier shared with the server-resilience report).

Invariant. One error classifier maps (transport error, HTTP status, Matrix errcode) to {transient, rateLimited(retryAfter), permanent(reason), authentication}. Unknown 5xx (including 520 to 530) and unparseable bodies are transient. 429 honours `retry_after_ms` or the `Retry-After` header with a cap and keeps the queue blocked. Permanent errors require user action and keep their position.

Regression test (proxy). Feed a matrix of responses to `/send`: 429 with `retry_after_ms: 2000`, 520 HTML, 502 empty body, 413 JSON, 400 `M_UNKNOWN`, connection reset. Assert classification and observed retry timing per case.

---

## 8. Local echo is slow because it waits on other work

Symptom. Local echo takes seconds, or a minute, to appear; the UI blocks during file upload; "add tests to verify the local echo is shown within 100 ms" (element-android#7308).

Root cause. The echo was produced at the end of a pipeline (after encryption, database write behind other writes, or after the sync lock was free) rather than at the start: Element Android 2020 showed the grey echo after about 15 s (element-android#1057, +9); Element iOS local echo "has become very slow" while syncing (element-ios#5821); Element X text echoes took multiple seconds (element-x-ios#1423); Element X iOS blocked the UI during file upload (element-x-ios#1283, S-Critical) and lacked local echo for uploads (element-x-ios#1288); thumbnails of just-uploaded images failed to show (element-x-ios#4591).

Triggers. Sync processing holding the store lock, encryption warm-up after login, large rooms, media.

Affected. element-android 2020 to 2022, element-ios 2022, Element X iOS 2022 to 2025.

Evidence:
- https://github.com/element-hq/element-android/issues/1057
- https://github.com/element-hq/element-android/issues/7308
- https://github.com/element-hq/element-ios/issues/5821
- https://github.com/element-hq/element-x-ios/issues/1423
- https://github.com/element-hq/element-x-ios/issues/1283
- https://github.com/element-hq/element-x-ios/issues/4591

Classification: ARCHITECTURAL (pipeline ordering and locking).

Invariant. The outgoing record insert (mode 1) uses a small dedicated write that does not queue behind sync batch processing, and the view model renders the echo from that record within one frame (16 ms target, 100 ms hard limit, measured with OSSignposter). For media, the echo uses the local file (and a locally generated thumbnail) immediately.

Regression test. While Fabric processes a 300-room catch-up sync (sync report, mode 9 setup), send a message; assert the echo appears within 100 ms (signpost interval in test). Send a 20 MB image; assert the echo with local thumbnail appears within 100 ms and the UI stays responsive.

---

## 9. Media sends not queued, not resumable, or sent to the wrong room

Symptom. Uploads that time out after about 30 s and delete themselves with no retry; failed file transfers not queued; a "Sending" spinner forever; cancelling then resending does nothing; a photo sent to the previously viewed room; voice messages that do not send on retry.

Root cause. Media uploads ran outside the message queue, bound to transient UI state:

- Element Web: uploads time out and cannot be retried; you cannot tell whether the first went through so you send duplicates (element-web#21343); failures no longer queued (element-web#23546).
- Element X Android: images stuck spinning "Sending" (element-x-android#4951), "Sending medias is super fragile": cancel then resend does nothing, caption and picture can be lost (element-x-android#4883); attachment sent to room A while the user was in room B because the send was bound to a stale navigation context (element-x-android#1277, S-Critical).
- Element Android: voice messages do not send on retry (element-android#8407).
- Rust SDK added media to the send queue with dependent upload steps and progress only in 2024 to 2025 (matrix-rust-sdk#4176, #5453, #5525).

Triggers. Slow links, app backgrounding during upload, navigation during upload, notification-driven navigation.

Affected. element-web 2022, element-android 2023, Element X Android 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/21343
- https://github.com/element-hq/element-web/issues/23546
- https://github.com/element-hq/element-x-android/issues/4951
- https://github.com/element-hq/element-x-android/issues/4883
- https://github.com/element-hq/element-x-android/issues/1277
- https://github.com/element-hq/element-android/issues/8407
- https://github.com/matrix-org/matrix-rust-sdk/pull/5525

Classification: ARCHITECTURAL (media as part of the queue model).

Invariant. A media message is one outgoing record whose steps (copy file into app storage, generate thumbnail, encrypt, upload thumbnail, upload file, send event) are persisted with their results, retried individually and resumable after restart. The target room is captured in the record at creation from the composer that created it, never read from navigation state later. Cancellation removes the record and its staged files atomically.

Regression test. Throttle uploads to 50 KB/s; start a 5 MB upload, navigate to another room, then SIGKILL Fabric halfway. Restart. Assert the upload resumes or restarts, completes, the event lands in the original room once, and a text sent after it arrives after it.

---

## 10. Dependent operations on pending events (edit, react, redact, reply)

Symptom. Retrying an unsent edit fails with "Can't send relation to unknown event"; editing a local echo produces an invalid event other clients choke on; reactions "eaten" on bad networks; redactions failing on rate limits with no retry; pinning a local echo sends a local ID.

Root cause. Relations to a pending event were built with the local ID (or sent independently) instead of being queued as dependents that resolve the target's event ID once it exists: Element Web edits of local echoes (element-web#10545, Z-Chronic; element-web#26554 invalid event; element-web#26778 retry fails, "Can't send relation to unknown event"); in 2025 Element Web simply disallowed pin and edit while a message has a send status (element-web#31158). Element X ate reactions under poor networks until reactions joined the send queue (matrix-rust-sdk#3663, dependent events in matrix-rust-sdk#3700, reactions to local echoes matrix-rust-sdk#3749). Redactions joined the queue only in 2026 (matrix-rust-sdk#6250, #6428), and the cached redaction it builds is hand-formatted JSON that comes out wrong for some room versions (matrix-rust-sdk#7164, open). Element Web never queued redactions (element-web#5898).

Triggers. Editing or reacting quickly after sending, slow encryption, rate limits, offline actions.

Affected. element-web 2018 to 2025, matrix-rust-sdk 2024 to 2026.

Evidence:
- https://github.com/element-hq/element-web/issues/10545
- https://github.com/element-hq/element-web/issues/26554
- https://github.com/element-hq/element-web/issues/26778
- https://github.com/element-hq/element-web/pull/31158
- https://github.com/matrix-org/matrix-rust-sdk/issues/3663
- https://github.com/matrix-org/matrix-rust-sdk/pull/3700
- https://github.com/matrix-org/matrix-rust-sdk/pull/6250
- https://github.com/matrix-org/matrix-rust-sdk/issues/7164
- https://github.com/element-hq/element-web/issues/5898

Classification: ARCHITECTURAL (queue dependency model). The relations report covers how local relations render.

Invariant. Edits, reactions, redactions, replies and pins are outgoing records in the same per-room queue. A record that targets a pending event stores the target as a `TransactionID` reference and is not sent until the target has an `EventID`; editing a still-queued message rewrites the queued content in place instead of sending an edit; redacting a still-queued message cancels it. Synthetic events cached locally are built with the same typed serializers used for network events.

Regression test. Offline: send M1, edit M1, react to M1, send M2, redact M2. Go online. Assert nio receives M1 with the edited content (either as original plus `m.replace` referencing M1's real event ID, or as a single edited send), the reaction targets M1's real ID, and M2 is never sent (or sent then redacted, per policy), with no 400 errors.

---

## 11. Encrypted pending events and crypto state coupling

Symptom. After reload, your own failed-to-send message shows as "Unable to decrypt"; messages sent offline are undecryptable for recipients until `/discardsession`; share-extension sends produce "duplicate message index" errors that can break the room's session; after a month offline the client sends undecryptable messages.

Root cause. When to encrypt and who owns the outbound Megolm session were not part of the queue design:

- Element Web on Rust crypto encrypted at send time, failed the PUT, and after reload tried to decrypt its own pending event using a fake ID that is not `$`-prefixed; Rust refused ("leading sigil is incorrect") (element-web#27334, still open).
- Element Android 1.5.18 (2023): messages written offline were encrypted and later sent, but recipients could not decrypt them; earlier versions worked (element-android#8245, +12), consistent with the room key share not being delivered or retried before the event.
- Element iOS share extension and main app both advanced the same outbound session, producing duplicate message indices (element-ios#7499, element-ios#7376, element-web#16428 "Duplicate message index").
- Element X after a month offline sent UTDs: it should have queued sends until it had processed the backlog of to-device and device-list changes (element-x-ios#1524, S-Critical).

Triggers. Offline sends, failed sends then reload, multiple processes sending, long offline periods with device-list changes.

Affected. element-web 2021 and 2024, element-ios 2023, element-android 2023, Element X iOS 2023.

Evidence:
- https://github.com/element-hq/element-web/issues/27334
- https://github.com/element-hq/element-android/issues/8245
- https://github.com/element-hq/element-ios/issues/7499
- https://github.com/element-hq/element-ios/issues/7376
- https://github.com/element-hq/element-web/issues/16428
- https://github.com/element-hq/element-x-ios/issues/1524

Classification: ARCHITECTURAL (crypto and process model).

Invariant. Only the process that owns sync and the crypto store encrypts and sends. Plaintext of pending messages is stored locally (protected by the store's encryption at rest) and encryption happens in the send worker, after catch-up sync and after the room key for the chosen session index has been shared successfully with the current recipient devices; the ciphertext and transaction ID are persisted together before the first network attempt so retries are byte-identical. The local echo is rendered from plaintext, never by decrypting its own ciphertext.

Regression test (killed process, offline). Fabric offline sends M1 in an encrypted room; reconnect; proxy fails the first `/send` with 503; SIGKILL; restart. Assert Fabric shows M1 as plaintext throughout, nio decrypts M1, and the first and retried requests carry identical ciphertext and txnId. Separate test: send from the agent (notification quick reply) while the app is the sync owner; assert the reply is enqueued to the owner and decrypts for nio.

---

## 12. Sending into a room whose state is not yet synced

Symptom. The first message in a new DM fails or is only shared with your own device; sending breaks after joining a room you were peeking; the first session after registration cannot send.

Root cause. The client sent immediately after a create or join call returned, before the resulting membership and encryption state had arrived through sync, so recipient lists and room state were incomplete: Element X iOS new DM (element-x-ios#1093), first DM message's Megolm session delivered only to own device (element-x-ios#1275, S-Critical, Frequent), Element Web after peeking (element-web#937, 2016), Element Web first session after registration (element-web#24831), verification with no existing DM (element-web#23819). The Rust SDK added a mechanism to wait until an API call's effect is visible in the store (matrix-rust-sdk#868, 2022).

Triggers. Create DM and send immediately, join and send immediately, invites accepted on another device, slow sync.

Affected. element-web 2016 to 2023, Element X iOS 2023.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/1093
- https://github.com/element-hq/element-x-ios/issues/1275
- https://github.com/element-hq/element-web/issues/937
- https://github.com/element-hq/element-web/issues/24831
- https://github.com/element-hq/element-web/issues/23819
- https://github.com/matrix-org/matrix-rust-sdk/pull/868

Classification: ARCHITECTURAL (operation sequencing). Related: server-resilience report, read-after-write mode.

Invariant. Room operations that change membership or encryption return only when their effect is observed in the local store via sync (or an explicit state fetch). The send worker for a room does not start encrypting until the room's state includes the user's own join and the current `m.room.encryption`, and membership is complete (sync report, mode 5).

Regression test. Fabric creates an encrypted DM with nio and sends a message within 10 ms of `createRoom` returning; nio joins 2 s later. Assert nio decrypts the first message (keys shared to nio's devices once membership is known, per invited-member rules) and Fabric never sends to a recipient set of only itself.

---

## 13. Sending from secondary processes (notification replies, share extensions)

Symptom. Replies sent from notifications appear before the messages they answer; quick replies to thread notifications go to the main timeline; share-extension images break the room's Megolm session.

Root cause. A second process sent directly with its own state: Element iOS NSE replies were appended before the sync response they responded to (element-ios#5456); Element Android's quick reply lost the thread relation (element-android#7475); Element iOS's share extension used its own copy of the outbound session (element-ios#7499).

Triggers. UNNotification text-input actions; share extensions; the Fabric background agent posting actionable notifications.

Affected. element-ios 2022 to 2023, element-android 2022.

Evidence:
- https://github.com/element-hq/element-ios/issues/5456
- https://github.com/element-hq/element-android/issues/7475
- https://github.com/element-hq/element-ios/issues/7499

Classification: ARCHITECTURAL (process model). Fabric's agent is exactly such a process.

Invariant. Secondary processes never call send endpoints. They write an outgoing record (with full relation context: reply target, thread root) into the shared store's queue under the cross-process lock and wake the sync owner. The owner sends in queue order after processing any sync data it has.

Regression test. With only the agent running, nio sends a thread reply; the test triggers the notification's reply action with "ok". Assert nio receives "ok" as a threaded reply to the right root, after the message it answers, and decryptable.

---

## 14. Composer drafts lost

Symptom. A nearly complete message thrown away when switching rooms, opening room info, viewing an image or toggling rich text; a discarded draft resurrecting; a message with a link silently not sent and lost.

Root cause. Draft text lived in view state destroyed on navigation, or the editor converted content lossily: Element Web discarded the first message of a new DM (element-web#27975); Element X iOS lost text on opening room info (element-x-ios#2275); Element X Android cleared input after viewing an image (element-x-android#870, S-Critical) and after "Report a problem" (element-x-android#5579); Element iOS rich text lost content switching modes (element-ios#7054); Element Web rich text editor lost messages containing links (element-web#26994, S-Critical); Element Android resurrected an explicitly discarded edit draft (element-android#698, S-Critical).

Triggers. Navigation, mode switches, app termination.

Affected. element-android 2019, element-ios 2022, element-web 2024, Element X 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/27975
- https://github.com/element-hq/element-x-ios/issues/2275
- https://github.com/element-hq/element-x-android/issues/870
- https://github.com/element-hq/element-ios/issues/7054
- https://github.com/element-hq/element-web/issues/26994
- https://github.com/element-hq/element-android/issues/698

Classification: local (but cheap to make structural: drafts are store records).

Invariant. Per-room (and per-thread) drafts, including reply and edit context, are persisted on every change (debounced) and restored on return; the composer's serialization to the event body is lossless for everything the composer can produce, verified by round-trip tests.

Regression test. Type a message with a link and a mention in room A, open room info, switch to room B, quit Fabric, relaunch, return to A: assert the draft and its reply context are intact; send it and assert nio receives the link and mention.
