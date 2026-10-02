# Sync correctness and room state: failure modes

Domain: sync-correctness-and-state. Group: sync-timeline.

This report covers how Element's clients, SDKs and the servers they talk to got the sync position, the derived room state and the "what is true right now" model wrong. Timeline gaps and ordering, sending and relations have their own reports; this one links to them where a failure crosses the boundary.

## Overview

The digest matched 1,382 complaint items for this domain.

By repo: matrix-rust-sdk 390, synapse 272, element-web 173, element-x-ios 127, matrix-js-sdk 86, element-x-android 84, sliding-sync 54, element-android 53, matrix-react-sdk 34, element-ios 33, hydrogen-web 29, element-meta 13, riot-android 11, element-call 9, matrix-ios-sdk 9, matrix-authentication-service 3, element-desktop 1, matrix-rust-components-swift 1.

By year: 2015 2, 2016 38, 2017 29, 2018 35, 2019 22, 2020 42, 2021 68, 2022 117, 2023 391, 2024 349, 2025 136, 2026 153. Synapse items carry December 2023 transfer dates, so the 2023 spike is partly an artefact; the rest of the spike is real and comes from the Element X and sliding sync rollout (2023 to 2024), which re-introduced most of the failure modes Element Web had already been through in 2016 to 2018.

What dominates, in order:

1. Sync position and data not committed together, and more than one consumer acknowledging the same stream. This loses to-device messages (UTDs) and events, and it has recurred in every client generation (Element Web 2016 to 2022, Element iOS NSE 2021 to 2022, sliding sync proxy 2022 to 2024, Element X 2023 to 2026).
2. Limited (gappy) syncs handled by clearing or reloading the timeline. Element Web did this in 2016; the Rust SDK did it again from 2023 until the event cache redesign of 2025.
3. Room state derived by replaying timeline state events, which breaks on forks, state resets, lazy-loaded membership and leave/rejoin cycles. MSC4222 (`state_after`) landed in 2024 to 2025 and membership bugs are still being filed in 2026.
4. Sync loops that die silently or spin. Every client shipped at least one version where sync stopped with no UI indication, and at least one where it spun several times a second.
5. Derived summaries (room list previews, member lists) maintained by separate pipelines that drift from the store.

The earliest items (2015 to 2017, element-web and riot-android) already describe the same classes as the 2025 to 2026 Element X items. That recurrence across codebases and teams is the strongest signal in the corpus that these are design problems, not coding slips.

Failure modes are ordered by severity times frequency.

---

## 1. Sync position persisted separately from the data it acknowledges

Symptom. After a crash, kill, upgrade or browser-tab eviction during sync processing, messages or to-device events from the interrupted batch never appear. For to-device this means lost room keys and permanent "Unable to decrypt" on messages that other devices can read. For room events it means silent holes ("~12 hours of history missing in all my rooms").

Root cause. A `since`/`next_batch` (or sliding sync `pos`, or to-device `since`) token is an acknowledgement. Once the client sends it on the next request, the server is free to delete everything before it (to-device messages are deleted on ack). Clients persisted the token before, or independently of, durable processing of the batch:

- Element Web/Android/iOS persisted the token before all to-device events in the response had been decrypted and stored, so a restart resumed from the newer token and the server had already discarded the older to-device chunk (element-meta#762, element-web#23113: a restart while 1,515 queued to-device messages were being processed dropped `m.room_key`s).
- Element Web stored the token in localStorage and the data in IndexedDB; when IndexedDB was unavailable or wiped the token survived and the client incrementally synced with nothing behind it (element-web#12131).
- The Rust SDK stored the to-device token in the state store, which the iOS notification process could not share safely, and moved it into the crypto store in 2023 so that the token and the Olm state it acknowledges live in the same store (matrix-rust-sdk#2323).
- On the server side the same ack semantics bite: the sliding sync proxy deletes all to-device events at or below the client's position, so resetting the proxy's sequence made it delete new events (sliding-sync#448).

Triggers and edge cases. Process killed between response receipt and commit; OS terminating a backgrounded app; browser freezing a tab; machine sleeping mid-sync (element-web#7905 "incompatible cache" after sleep); store write failing (quota, disk full) while the token write succeeds; a second process sharing the store; schema migration that drops one store but not the other.

Affected. element-web/matrix-js-sdk 2016 to 2022, element-android 2022, element-ios 2021 to 2022, matrix-rust-sdk 2023, sliding-sync proxy 2022 to 2024.

Fix history and recurrence. Each client patched its own ordering: js-sdk set the token synchronously before incremental sync (matrix-js-sdk#604, 2018), the to-device queue was persisted to storage (element-meta#673), the Rust SDK moved the to-device token (matrix-rust-sdk#2323). None of these is a single invariant; each was a patch for the store layout of the day, and the problem returned with each new store or process (proxy, NSE, Element X).

Evidence:
- https://github.com/element-hq/element-meta/issues/762
- https://github.com/element-hq/element-web/issues/23113
- https://github.com/element-hq/element-web/issues/12131
- https://github.com/matrix-org/matrix-rust-sdk/pull/2323
- https://github.com/matrix-org/sliding-sync/issues/448
- https://github.com/matrix-org/matrix-js-sdk/pull/604
- https://github.com/element-hq/element-web/issues/7905
- https://github.com/element-hq/element-web/issues/21052

Classification: ARCHITECTURAL (persistence and ordering model).

Invariant. For every sync response, the new position token and every durable effect of that response (events, state, account data, receipts, to-device payloads, Olm/Megolm state changes) commit in one SQLite transaction. The token is only ever read from that same database. If the transaction does not commit, the next request reuses the previous token, and processing a redelivered batch is idempotent (upserts keyed by event ID and to-device message identity).

Regression test (fault injection, killed process). With tuwunel and a matrix-nio peer: nio shares a new Megolm session with Fabric (to-device `m.room_key`) and sends five encrypted messages. Kill the Fabric sync owner with SIGKILL at each of N injection points (after HTTP body received, mid-decrypt, after event writes, before commit, after commit). Restart. Assert all five messages decrypt and appear exactly once, and the stored token equals the last committed `next_batch`.

---

## 2. More than one consumer acknowledging the same device's sync stream

Symptom. To-device messages (room keys, verification, call signalling) "stolen" by another consumer, producing UTDs, stuck verifications or broken calls; occasionally two writers corrupting shared state.

Root cause. To-device delivery is a per-device queue that is deleted on acknowledgement. Any second sync loop for the same device (another tab, a notification extension, a proxy polling on the client's behalf) races for it:

- Two Element Web tabs: tab 2's next `/sync` acknowledges and deletes a to-device message that tab 1 was about to receive (element-web#21039; element-call#170 "Everything will break if you have two browser tabs open").
- Element Web merely calling the sliding sync endpoint on startup made the proxy start polling Synapse with the user's token, so the proxy received some of the client's to-device messages instead of the client (element-web#27426, S-Critical).
- Switching from native simplified sliding sync back to the proxy reused the other system's `since` token, so the proxy delivered nothing (matrix-rust-sdk#3993).
- Element X's cross-process lock between the app and the iOS NSE did not actually exclude concurrent "encryption syncs" (matrix-rust-sdk#3313).

Triggers. Multiple windows/processes; app plus background agent both alive across a handover; feature flags switching sync protocol; a lock lease that expires while a request is in flight.

Affected. element-web 2022 to 2024, element-call 2022, matrix-rust-sdk and Element X iOS 2024.

Fix history. Element Web added a "Element is open in another window" lock (which itself caused element-web#28168, S-Critical); the Rust SDK added a cross-process lock with store generation counters and later "dirty lock" handling (matrix-rust-sdk#4874, #6404). These were added after shipping, and each needed further fixes.

Evidence:
- https://github.com/element-hq/element-web/issues/21039
- https://github.com/element-hq/element-web/issues/27426
- https://github.com/matrix-org/matrix-rust-sdk/issues/3993
- https://github.com/matrix-org/matrix-rust-sdk/issues/3313
- https://github.com/element-hq/element-call/issues/170
- https://github.com/element-hq/element-web/issues/28168

Classification: ARCHITECTURAL (process model). Fabric's requirements already mandate a single sync owner with a lease; this mode is why.

Invariant. At most one in-flight request that can acknowledge the device's to-device or room stream exists at any instant, across all Fabric processes. Lease handover only happens between requests, never during one. Every stored position token is tagged with the protocol and endpoint that issued it (classic sync, simplified sliding sync), and a token is never sent to a different endpoint; switching protocol starts that protocol from scratch while to-device ordering is preserved.

Regression test. Proxy between Fabric and tuwunel counts concurrent `/sync` requests per access token. Run app and agent; force 50 lease handovers (quit/launch app, kill app) while nio sends a room key plus a message every 500 ms. Assert concurrent count never exceeds 1, zero UTDs, and every message notified or displayed exactly once.

---

## 3. Limited (gappy) sync handled by clearing or reloading the timeline

Symptom. After a gap (device asleep, app backgrounded, long offline), the timeline flashes empty and reloads, scroll position jumps to the bottom while the user is reading history, unsent local echoes disappear, or scrollback stops working. In older Element Web the client instead forward-paginated through everything it had missed.

Root cause. The client had no persistent representation of "there are unknown events between A and B". On `limited: true` it either threw the timeline away and started again from the sync batch, or tried to make the timeline contiguous immediately:

- 2016: Element Web forward-paginated the whole gap after resume (element-web#932); scrollback vanished if a catch-up sync failed (element-web#981, #1306, #579); the eventual fix was to reload the timeline on a gappy sync (matrix-react-sdk#178), which in turn hid new events when scrolled up (element-web#7361, open since 2018).
- 2023 to 2025: the Rust SDK cleared the timeline on sliding sync reset and on limited syncs (matrix-rust-sdk#1413 "Clear the timeline when sliding-sync loop is reset ... to avoid gaps"), which produced full timeline reloads on every sync (element-x-android#1281), resets while reading scrollback (matrix-rust-sdk#2018, element-x-ios#3185), lost failed local echoes (fixed by matrix-rust-sdk#2355), flicker (batched by matrix-rust-sdk#3967), and "timeline events cleared to zero" for SDK users (matrix-rust-sdk#4956, 2025).
- Leaks: js-sdk kept non-live timelines alive across limited syncs until it force-cleared them (matrix-js-sdk#395).

Triggers. Any sync where more events arrived than the timeline limit (default 10 to 20): resume from sleep, OS background suspension, network loss, busy rooms, a sliding sync connection expiry, or a server deciding to send a limited timeline because of redaction floods (synapse#18492).

Affected. element-web 2016 to 2018 and still open; matrix-rust-sdk, Element X iOS/Android 2023 to 2025.

Fix history and recurrence. The Rust SDK replaced "clear on limited" with a persistent event cache built on a linked chunk with explicit gap chunks (matrix-rust-sdk#3280, #4632 in 2025). That is a redesign, adopted about two years after Element X shipped; Element Web never adopted it. See the timeline report for the gap-representation failures that followed.

Evidence:
- https://github.com/element-hq/element-web/issues/932
- https://github.com/element-hq/element-web/issues/981
- https://github.com/matrix-org/matrix-react-sdk/pull/178
- https://github.com/element-hq/element-web/issues/7361
- https://github.com/matrix-org/matrix-rust-sdk/pull/1413
- https://github.com/matrix-org/matrix-rust-sdk/issues/2018
- https://github.com/element-hq/element-x-android/issues/1281
- https://github.com/element-hq/element-x-ios/issues/3185
- https://github.com/matrix-org/matrix-rust-sdk/issues/4956

Classification: ARCHITECTURAL (persistence and timeline model).

Invariant. A limited sync never deletes or hides stored events, local echoes or the user's scroll anchor. It appends the new batch and records a gap (with the `prev_batch` token) between the last known event and the new batch. Gaps are filled lazily by pagination only when the viewport needs them.

Regression test. Fabric open on room R scrolled 200 events up. Disconnect Fabric (proxy drops traffic). nio sends 100 messages. Reconnect. Assert: the anchored event stays at the same screen offset, no stored event is removed, exactly one gap is recorded, and scrolling down fills it with exactly the 100 messages in order. Repeat with an unsent local echo present; it must survive.

---

## 4. Gap detection trusts the `limited` flag or a heuristic that is wrong

Symptom. Messages silently missing between two runs of history, with no spinner and no way to load them; or the opposite, a gap inserted on every sync so the cache never serves history.

Root cause. `limited` is a server hint and can be wrong or absent; sliding sync originally had no `limited` at all (the Rust SDK had to emulate it, matrix-rust-sdk#2278). The Rust SDK added a heuristic ("if every event in this batch is already known, drop the `prev_batch` gap") which broke once the SDK started inserting the user's own sent events into the cache: a sync containing only your own messages looked "all duplicates" and the gap was discarded with history behind it (matrix-rust-sdk#6190, 2026). The thread cache had the opposite bug and inserted a gap on every non-limited sync (matrix-rust-sdk#7036, 2026). Synapse had its own bug computing state for non-gappy syncs (synapse#16942). The sliding sync proxy lost events sent in quick succession across a reconnect (sliding-sync#56, matrix-rust-sdk#1742).

Triggers. Server returns `limited: false` with a `prev_batch` that does not connect; own events echoed through sync; several messages in quick succession across reconnect; redaction floods (synapse#18492).

Affected. matrix-rust-sdk 2023 to 2026, sliding-sync proxy 2023, synapse 2024.

Fix history. Heuristic patched repeatedly; no change to the model of "how do I know two runs are contiguous".

Evidence:
- https://github.com/matrix-org/matrix-rust-sdk/pull/6190
- https://github.com/matrix-org/matrix-rust-sdk/issues/7036
- https://github.com/matrix-org/matrix-rust-sdk/pull/2278
- https://github.com/matrix-org/matrix-rust-sdk/issues/1742
- https://github.com/matrix-org/sliding-sync/issues/56
- https://github.com/element-hq/synapse/pull/16942
- https://github.com/element-hq/synapse/issues/18492

Classification: ARCHITECTURAL (timeline persistence model).

Invariant. Contiguity is proven, never assumed. Two runs are joined only when the new batch overlaps a known event by event ID in the expected position, or the server's `prev_batch` equals a token already recorded at that boundary. Otherwise a gap is recorded. Local echoes and own-sent events never count as evidence of contiguity.

Regression test (malformed server response via proxy). Proxy rewrites `limited: true` to `false` on a sync that skipped 30 events. Assert Fabric still records a gap (because the batch does not overlap) and pagination recovers all 30. Second case: a sync that contains only Fabric's own just-sent event after a 30-event gap; assert the gap is kept.

---

## 5. Lazy-loaded membership goes stale after gaps; Synapse behaviour encoded as protocol

Symptom. Member list missing people ("thinks I am the only person in the DM"), "Empty room" names, invitees shown as still invited after joining, and, most seriously, encrypted messages sent without keys for members the client did not know about, so recipients get UTDs.

Root cause. With lazy loading, a client only receives member events for senders in the returned timeline. After a gappy incremental sync, membership changes inside the gap are not delivered. Element Web assumed its cached member list stayed valid across gaps. In 2018 Synapse worked around the client bug by disabling lazy loading on gappy incremental syncs (matrix-org/synapse#3840), so Element "gets away with it because Synapse doesn't implement this particular bit of the spec. Other spec-compliant implementations could cause the bug to resurface" (richvdh on element-web#7211). Conduit-family servers do lazy load on incremental syncs, and Element Web then sends undecryptable events (element-web#27285, 2024). Similar staleness: state incomplete on join with LL (element-web#7303), memberlist only heroes (element-web#7766), clear-cache LL regression (element-web#12513), memberlist out of sync in fresh DM causing UISIs (element-web#20962, S-Critical), Riot Android "Empty room" (riot-android#2671), Element iOS "Empty Room" (element-ios#2020). In 2026 Synapse's `state_after` plus leave/rejoin still produced a cached `leave` that suppressed a fresh out-of-band member load (synapse#19478) and missing hero members (synapse#19455); element-meta#3315 (2026) is a UTD because the sender did not know the recipient had joined after a gappy sync.

Triggers. Gappy incremental syncs; leave/rejoin or kick/reinvite while offline; clear cache; servers other than Synapse; first message in a new DM.

Affected. element-web 2018 to 2026, riot-android 2018, element-ios 2018, synapse 2018 to 2026.

Fix history and recurrence. Server-side workaround (2018), client patches per symptom, then MSC4222 (2024). Recurred in 2022 (DMs) and 2026 (state_after). This is directly relevant to Fabric because tuwunel is a Conduit-family server.

Evidence:
- https://github.com/element-hq/element-web/issues/7211
- https://github.com/matrix-org/synapse/pull/3840
- https://github.com/element-hq/element-web/issues/27285
- https://github.com/element-hq/element-web/issues/7303
- https://github.com/element-hq/element-web/issues/20962
- https://github.com/element-hq/riot-android/issues/2671
- https://github.com/element-hq/synapse/issues/19478
- https://github.com/element-hq/synapse/issues/19455
- https://github.com/element-hq/element-meta/issues/3315

Classification: ARCHITECTURAL (state model and crypto recipient computation).

Invariant. The member set used to choose Megolm recipients is never a lazily loaded subset. Each room tracks "members complete as of position P"; any gap after P invalidates completeness, and an encrypted send first refreshes membership (`/members` with `at` or a full load) and device lists. Display may use partial membership, but it is typed as partial.

Regression test (tuwunel, Conduit-family LL behaviour). Fabric (lazy loading on) joins encrypted room R with nio user Bob and opens the member list. Fabric goes offline. Carol (second nio) joins R and Bob sends 50 messages (forces a limited sync). Fabric reconnects and sends an encrypted message. Assert Carol decrypts it. Repeat with Carol leaving and rejoining in the gap.

---

## 6. Room state derived by replaying timeline state events

Symptom. Display names revert to months-old values ("zombie displaynames"), members vanish from the list, power levels drop to 0 after a reconnect, room names fall back to "Someone and 3788 others", encryption appears disabled. Usually "fixed by clear cache".

Root cause. Clients computed current state as "state block, then apply every state event in the timeline in arrival order". That is wrong when the timeline contains state events from a fork that lost state resolution, old events delivered late via `get_missing_events` (element-meta#1491), or when Synapse's `state` block does not actually return current state for forked DAGs (synapse#16940) or omits state when events are filtered (synapse#16928). The js-sdk's per-member objects then drifted from the member events they were built from (element-web#20981, #20999: "the RoomMember object had the correct event but an old `name`"; reverted feature), power levels were recomputed wrongly after a long disconnect (matrix-js-sdk#5041, S-Critical, 2025), and `room.currentState` lagged writes (matrix-js-sdk#275, 2016). MSC4222 `state_after` was introduced so timeline state events no longer mutate state and a full post-sync state arrives explicitly (matrix-js-sdk#4487); its first implementation was partially reverted (matrix-js-sdk#4532), and Synapse's `state_after` still had holes in 2025 to 2026 (synapse#18793 leave missing, #19455).

Triggers. Forked DAGs, federation backfill, state resets, gappy syncs, reconnect after long offline, servers that do or do not support `state_after`.

Affected. matrix-js-sdk/element-web 2016 to 2026, synapse 2024 to 2026, every client that used "Z-Cache-Confusion" as a label (22 items, 2018 to 2022; for example element-web#8246 "Missing room name, fixed by clear cache", element-web#7843 "Potential client/server state mismatch bugs").

Fix history. Ten years of patches, then a protocol change (MSC4222) that clients must opt into, and which is not universally implemented.

Evidence:
- https://github.com/element-hq/synapse/issues/16940
- https://github.com/element-hq/synapse/issues/16928
- https://github.com/element-hq/element-meta/issues/1491
- https://github.com/matrix-org/matrix-js-sdk/pull/4487
- https://github.com/matrix-org/matrix-js-sdk/pull/4532
- https://github.com/element-hq/element-web/issues/20981
- https://github.com/matrix-org/matrix-js-sdk/issues/5041
- https://github.com/element-hq/element-web/issues/8246
- https://github.com/element-hq/element-web/issues/7843
- https://github.com/element-hq/synapse/issues/18793

Classification: ARCHITECTURAL (state model).

Invariant. Current room state is a map keyed by (type, state_key) that is replaced, not patched, from authoritative sources: `state_after` when the server provides it; otherwise the `state` block plus timeline state events applied in server stream order only for a non-limited, contiguous batch. Derived per-member and per-room values (display name, avatar, power level, encryption) are pure functions of that map, recomputed on change, never stored separately. A "resync room state" operation (full `/state`) exists and is triggered on detected inconsistency.

Regression test. Mock server via proxy: deliver a timeline containing an old `m.room.member` (display name "Old") after a newer one ("New"), with `state_after` listing "New". Assert Fabric shows "New". Without `state_after` (proxy strips it), deliver a gappy sync and assert Fabric fetches `/state` or `/members` before trusting the result. With tuwunel: rename via nio during a Fabric disconnect, force a limited sync, assert the new name.

---

## 7. The sync loop dies or stalls silently

Symptom. Rooms stop updating, messages stop arriving, but the app shows no offline banner or spinner; the user only notices because another device is ahead. Recovery requires a restart.

Root cause. The sync loop was a chain of async calls with no supervisor. An exception, a store error or a deadlock ended or wedged it, and no other component observed its liveness:

- Element Web: sync loop stopped for unknown reasons (element-web#26608 S-Critical; #25598 still retrying "Connectivity lost" while other requests worked); stopped silently when the disk filled because IndexedDB closed (element-web#18895, S-Critical); stopped when the tab went inactive (element-web#7620); js-sdk reported `SYNCING` while stopped (matrix-js-sdk#2302); kept re-requesting an old `since` after a successful response (element-web#16505).
- Riot Android: stuck after network switches with no banner (riot-android#2125), stuck after being killed in background (riot-android#1340).
- Element X: stuck sync after backgrounding (element-x-ios#757, X-Regression), stuck on bad connectivity with no spinner (element-x-ios#3115, #3130), background-refresh tasks stopping the foreground sync (element-x-ios#3478, fixed by #3481, #3488, #3501, #3564), deadlock opening room details (element-x-android#1235), a bounded internal channel blocking the main thread forever (element-x-ios#998), a `distinctUntilChanged` that kept sync blocked (element-x-android#1044), and in 2026 the sync service reaching `Terminated` after `M_UNKNOWN_POS` and staying there unless the app restarted it (element-x-android#7692).
- Rust SDK: deadlock when a handler called `room.members()` while the sync lock was held (matrix-rust-sdk#5091).

Triggers. OS suspension and resume, network changes, store errors (disk full, locked database), app lifecycle callbacks racing with sync start/stop, handlers re-entering the SDK.

Affected. riot-android 2017 to 2018, element-web 2018 to 2024, matrix-js-sdk 2022, Element X iOS and Android 2023 to 2026, matrix-rust-sdk 2025.

Fix history and recurrence. Fixed per incident, in every client, for a decade; 2026 still has new instances. element-web#19374 ("We have no UI indication when the app is stuck syncing and showing stale room history") has been open since 2021.

Evidence:
- https://github.com/element-hq/element-web/issues/26608
- https://github.com/element-hq/element-web/issues/18895
- https://github.com/element-hq/riot-android/issues/2125
- https://github.com/element-hq/element-x-ios/issues/3478
- https://github.com/element-hq/element-x-android/issues/1235
- https://github.com/element-hq/element-x-ios/pull/998
- https://github.com/element-hq/element-x-android/pull/7692
- https://github.com/matrix-org/matrix-rust-sdk/issues/5091
- https://github.com/element-hq/element-web/issues/19374

Classification: ARCHITECTURAL (concurrency model and supervision).

Invariant. Sync runs under a supervisor that never lets it terminate while the session is valid: every failure leads to a classified retry with backoff. Liveness is observable: "last successful sync" and "current sync state" are published to the UI and to logs, and a watchdog restarts the loop if no request completes within twice the long-poll timeout. Event handlers and UI observers never run while holding the sync write lock. Store errors (disk full, database locked) surface as a persistent user-visible error, not a dead loop.

Regression test (fault injection). Against tuwunel through a proxy: (a) the proxy accepts a `/sync` request and never responds; (b) returns 500 with an HTML body; (c) SQLite returns `SQLITE_FULL` on commit (test hook); (d) the app is suspended for 10 minutes (simulated by pausing the process). After each fault clears, assert a nio message appears within 2 long-poll periods, and that while the fault was active the UI state was "stale" or "offline", never "synced".

---

## 8. Sync retry storms and busy loops

Symptom. Battery drain, data use, server load: tens of thousands of syncs per day, "constantly Syncing and flashing offline", a client hammering a server with the same failing request.

Root cause. Retry paths without backoff or without distinguishing deterministic failures from transient ones:

- Element Android synced every 2 to 3 seconds after a call, 11,771 syncs in one day (element-android#2163, S-Critical); retried endlessly when the network dropped mid-sync (element-android#1947); reprocessed a huge sync (54k memberships in Matrix HQ) forever because processing never finished before backgrounding cancelled it, and replayed to-device events each time (element-android#5162).
- Rust SDK: a sync response containing one mxid longer than 255 bytes failed to deserialize and was immediately re-requested with the same parameters, a busy loop (matrix-rust-sdk#1973); a TLS `NotValidYet` error caused by a wrong device clock looped fast (matrix-rust-sdk#2050); retries on `M_UNKNOWN_POS` grew the requested ranges each time (matrix-rust-sdk#2103); the loop restarted on "expired session" repeatedly (element-x-android#880).
- Element X Android "endless syncing-offline loop" (element-x-android#4336, #5567, 2025).
- Server side: Synapse returning `/sync` immediately every time made Element tight-loop (synapse#15824).

Triggers. Deterministic decode failures, clock skew, server returning instantly, network flapping, sliding sync session expiry, calls holding wakelocks.

Affected. element-android 2020 to 2022, matrix-rust-sdk 2023, Element X Android 2023 to 2025, synapse 2023.

Fix history. Backoff added per path; "ignoring sync error" logging in the FFI layer hid the loop for months.

Evidence:
- https://github.com/element-hq/element-android/issues/2163
- https://github.com/element-hq/element-android/issues/1947
- https://github.com/element-hq/element-android/issues/5162
- https://github.com/matrix-org/matrix-rust-sdk/issues/1973
- https://github.com/matrix-org/matrix-rust-sdk/issues/2050
- https://github.com/matrix-org/matrix-rust-sdk/pull/2103
- https://github.com/element-hq/element-x-android/issues/4336
- https://github.com/element-hq/synapse/issues/15824

Classification: ARCHITECTURAL (sync engine policy), cheap to get right up front.

Invariant. The sync engine enforces a minimum interval between successive requests that do not advance the position (even on 200), exponential backoff with jitter on any error, and a cap on identical retries of a response that cannot be processed: after K failures the batch is processed in degraded mode (bad items quarantined, see the server-resilience report) rather than retried. Processing a batch is resumable or bounded so backgrounding cannot cause infinite re-processing.

Regression test (proxy). (a) Proxy answers every `/sync` immediately with the same `next_batch` and no data: assert Fabric issues at most a bounded number of requests per minute. (b) Proxy injects an invalid 300-byte mxid into `device_lists.changed`: assert sync continues and the mxid is ignored. (c) Proxy returns TLS errors for 5 minutes: assert request rate decays exponentially.

---

## 9. Sync responses applied non-atomically or on the UI thread

Symptom. After wake, the room list "trickles" for 20 to 30 seconds and bounces around so you cannot click anything; the UI freezes for seconds while sync data is saved; storage left "possibly inconsistent"; a sync transaction aborts and bricks sync.

Root cause.

- Element Web after the Rust crypto migration processed incremental syncs gradually, emitting updates as each room finished (element-web#27360, "This used to either happen very fast, or possibly even atomically").
- js-sdk serialized the whole sync accumulator on the main thread (matrix-js-sdk#4961: 2.5 s freeze in `recursiveMapToObject`), and emitted one refresh per member event so a power-level change refreshed every room tile (element-web#3856, 2017).
- Hydrogen wrote each sync in one IndexedDB transaction, but a unique-index violation or a browser-initiated abort mid-write left the transaction failed and sync bricked: "Could not abort sync transaction, the sync response was probably only partially written and may have put storage in a inconsistent state" (hydrogen-web#180, #50, #340, #145).
- The Rust SDK decoupled the event cache from sync processing via a broadcast channel, which means errors cannot be tied to a sync iteration and the iteration cannot be retried (matrix-rust-sdk#5500, open meta issue); sliding sync response processing did not take the sync lock and could overwrite concurrent state (matrix-rust-sdk#3051).
- The worst consequence of partial application is a security one: Element Web's `/sync` processing threw midway through a new DM, persisted only `m.room.create` and `m.room.member`, and the initiator's client therefore did not know the room was encrypted and sent in the clear while the other side encrypted (element-web#19705, S-Critical, 2021). A "bad" initial sync similarly persisted wrong room details for one session permanently (element-web#16749).

Triggers. Large catch-up syncs, many rooms, crypto work interleaved with state application, browser/OS aborting transactions on sleep.

Affected. element-web 2017 and 2024, matrix-js-sdk 2025, hydrogen-web 2020 to 2021, matrix-rust-sdk 2024 to 2025.

Fix history. Not fixed in Element Web; Hydrogen proposed moving sync to a worker (hydrogen-web#1041); Rust SDK meta issue open.

Evidence:
- https://github.com/element-hq/element-web/issues/27360
- https://github.com/matrix-org/matrix-js-sdk/issues/4961
- https://github.com/element-hq/element-web/issues/3856
- https://github.com/element-hq/hydrogen-web/issues/180
- https://github.com/element-hq/hydrogen-web/issues/50
- https://github.com/matrix-org/matrix-rust-sdk/issues/5500
- https://github.com/matrix-org/matrix-rust-sdk/pull/3051
- https://github.com/element-hq/element-web/issues/19705
- https://github.com/element-hq/element-web/issues/16749

Classification: ARCHITECTURAL (concurrency model and persistence).

Invariant. Each sync response is decoded, decrypted where possible and written in one transaction on a background actor; the UI observes a new immutable snapshot version only after commit, so it never sees half a response. Constraint violations on individual items are handled inside the transaction (upsert or quarantine), never by aborting the whole batch. The main thread does no JSON or database work for sync.

Regression test. Seed tuwunel with an account in 500 rooms; take Fabric offline; nio posts one message in each of 300 rooms. Reconnect. Using an OSSignposter interval and a test observer: assert the room list observer receives exactly one snapshot for that sync batch, main-thread hangs stay under 50 ms, and the commit is a single transaction. Inject a duplicate event (same event ID twice in one response, via proxy) and assert the batch still commits. Inject a processing fault (test hook throws while handling the third room of a batch) and assert nothing from that batch is persisted, the token is not advanced, and on retry a new encrypted DM created in that batch is known to be encrypted before any send is allowed.

---

## 10. Room membership lifecycle transitions leave stale per-room data

Symptom. After leave and rejoin, kick and reinvite, or decline and reinvite: the room is missing from the list, shown as "historical", stuck as an invite that cannot be rejected, shown with no name, or the timeline fails to load with store errors.

Root cause. Per-room data (state, timeline cache, summary, "forgotten" flags) was keyed by room ID only and partially reset on leave, so the next membership epoch inherited stale fragments. Servers made it worse:

- Synapse can put the same room in both `leave` and `invite` in one `/sync` response when a user is kicked and reinvited between syncs; js-sdk processed them in the wrong order and ended up "left" (synapse#14683).
- Synapse's sliding sync kept a room's `forgotten` flag after rejoin, so the room was never sent to new logins ("downside of having two sources of truth", synapse#17781, fixed by #17835).
- Rust SDK: left rooms reappearing as joined with the SQLite store (matrix-rust-sdk#5348), a room not reappearing after kick and reinvite (matrix-rust-sdk#6103, 2026), SQLite event cache inconsistency after decline then rejoin (matrix-rust-sdk#6705, 2026).
- Element Web: rejoining a previously left room shows an infinite spinner (element-web#7352), rejoined rooms disappear until clear cache (element-web#16265), invites stuck after rejecting when the remote server is unreachable (element-web#3743, element-web#3462).

Triggers. Membership changes while the client is offline; multiple devices acting on membership; forget; remote server unreachable during reject.

Affected. element-web 2017 to 2021, synapse 2023 to 2024, matrix-rust-sdk 2025 to 2026.

Evidence:
- https://github.com/element-hq/synapse/issues/14683
- https://github.com/element-hq/synapse/issues/17781
- https://github.com/element-hq/synapse/pull/17835
- https://github.com/matrix-org/matrix-rust-sdk/issues/5348
- https://github.com/matrix-org/matrix-rust-sdk/issues/6103
- https://github.com/matrix-org/matrix-rust-sdk/issues/6705
- https://github.com/element-hq/element-web/issues/7352
- https://github.com/element-hq/element-web/issues/16265
- https://github.com/element-hq/element-web/issues/3743

Classification: ARCHITECTURAL (data model).

Invariant. A room's local data carries a membership epoch. Leaving ends the epoch; a later join or invite starts a new one and never reads cached timeline or summary data from a previous epoch without revalidation. When a single sync response mentions a room in more than one membership section, the section containing the event with the highest stream position wins (compare the membership events' positions, not section order).

Regression test. tuwunel with nio admin. (a) nio kicks Fabric and immediately reinvites while Fabric is offline; reconnect; assert the room is an invite and accepting it loads history. (b) Fabric declines an invite, nio reinvites, Fabric accepts; assert the timeline paginates without errors. (c) Fabric leaves and forgets, rejoins via another device (second Fabric instance or nio with the same account); assert the room appears on the original device.

---

## 11. Derived summaries drift from the store

Symptom. Room list previews minutes behind the timeline, previews of deleted or edited-away messages, local echoes not reflected in previews, previews of random old cached events, room order lagging.

Root cause. "Latest event", unread counts and member summaries were computed by code paths separate from the timeline (a separate sync pipeline, a separate cache, or a broadcast channel that drops updates when it lags). Element X: previews and ordering 30 to 90 seconds behind (element-x-ios#1173, S-Critical; one fix was caching the room objects so they were not rebuilt, matrix-rust-sdk#2163), stale previews from old cached events (element-x-ios#3007), local echoes not in previews (element-x-ios#1294, #1192), redacted message still in the room list (element-x-ios#3068), edits never reflected (element-x-ios#2683). The Rust SDK's room-info broadcast channel overflowed at 100 updates and was enlarged to 65,535 with lag logging (matrix-rust-sdk#4013); it took a "Latest Event API" meta issue to redesign (matrix-rust-sdk#4112, #4942). Element Web: deleted events visible in previews for years (element-web#17893, fixed in 2024 by reusing timeline hiding logic, matrix-react-sdk#12434); preview one message behind (element-web#20158).

Triggers. Edits, redactions, local echoes, decryption arriving later than the event, hidden event types, bursts of updates.

Affected. element-web 2021 to 2024, Element X 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/1173
- https://github.com/element-hq/element-x-ios/issues/3007
- https://github.com/element-hq/element-x-ios/issues/2683
- https://github.com/element-hq/element-x-ios/issues/3068
- https://github.com/matrix-org/matrix-rust-sdk/pull/4013
- https://github.com/matrix-org/matrix-rust-sdk/issues/4112
- https://github.com/element-hq/element-web/issues/17893
- https://github.com/matrix-org/matrix-react-sdk/pull/12434

Classification: ARCHITECTURAL (data flow). The room list report owns the UI side; the root cause is the sync/store pipeline.

Invariant. Every summary shown in the UI (latest visible event, unread and highlight counts, room name, avatar) is a function of the store, recomputed in the same transaction that changes its inputs (event insert, edit, redaction, decryption, local echo state change). There are no lossy fan-out channels in the derivation path; observers can coalesce updates but cannot miss the final value.

Regression test. nio sends M1, M2 to room R; Fabric shows M2 as preview. nio edits M2, then redacts it: assert previews read "M2 edited" then M1 (or "Message deleted" per product decision) within one sync. Fabric sends M3 while offline: preview shows M3 (sending) immediately. Burst test: 500 rooms updated in one sync; assert every preview matches the timeline's latest visible event.

---

## 12. Sliding sync session and position semantics

Symptom. Rooms missing from the list, rooms appearing twice or flickering, a room timeline that never updates because the room was not subscribed, to-device catch-up stuck so UTDs pile up, blank screens after the server expired the connection.

Root cause. Sliding sync (proxy, then MSC4186 simplified) adds server-side connection state that clients must keep in step with: `pos`, lists, ranges, subscriptions and sticky parameters. Failures:

- `pos` stuck at a value so to-device never caught up (element-x-ios#599).
- Duplicated responses for the same `pos` applied twice, corrupting list operations; the client had to remember the last 20 positions and ignore repeats (matrix-rust-sdk#2395).
- `M_UNKNOWN_POS` handling grew requests or looped (matrix-rust-sdk#2103, element-x-android#880); Synapse deletes connections after 7 days unused, and in 2026 Element X Android showed a blank screen because the sync service terminated (element-x-android#7692).
- Server restart left unknown tokens that made Synapse resend everything slowly (synapse#17529).
- Room not subscribed, so its timeline was dead (element-x-ios#1242); duplicate room IDs producing holes in the list (element-x-ios#1157); rooms flicker (element-web#23841); device-list updates not delivered (element-x-ios#3235); rooms not sent at all (synapse#17781).

Triggers. Server restarts, connection expiry after suspension, rapid list scrolling, network flapping, switching between proxy and native.

Affected. sliding-sync proxy 2022 to 2024, matrix-rust-sdk and Element X 2023 to 2026, synapse 2024.

Fix history. Element X has been sliding-sync-only since 2023; each failure was patched in the SDK or server. Fabric must choose its sync protocol knowing this history. tuwunel exposes simplified sliding sync, and classic `/sync` is universally supported.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/599
- https://github.com/matrix-org/matrix-rust-sdk/pull/2395
- https://github.com/matrix-org/matrix-rust-sdk/pull/2103
- https://github.com/element-hq/element-x-android/pull/7692
- https://github.com/element-hq/synapse/pull/17529
- https://github.com/element-hq/element-x-ios/issues/1242
- https://github.com/element-hq/element-x-ios/issues/1157
- https://github.com/element-hq/element-x-ios/issues/3235

Classification: ARCHITECTURAL (sync model).

Invariant. Whatever protocol is used, the sync layer exposes one abstract contract to the rest of the app: ordered batches with a durable position, explicit gaps and explicit "connection reset". Connection reset (`M_UNKNOWN_POS`, expired connection) is a normal, tested transition: it clears server-side connection assumptions, keeps all local data, restarts with a small request and resubscribes the visible room. Responses are deduplicated by position. If the protocol is sliding sync, the room the user is looking at is subscribed before its timeline is shown as live.

Regression test (proxy). (a) Return `M_UNKNOWN_POS` on the next request; assert no local data loss, the visible room resubscribed, and a nio message arrives. (b) Replay a previous response with the same `pos`; assert no duplicate list entries or events. (c) Restart tuwunel mid-session; assert recovery within 2 timeouts.

---

## 13. Account data and other whole-object writes clobber newer server state

Symptom. A user's DM list wiped ("my People section disappeared apart from one random guy"), settings reverting, accepted terms forgotten.

Root cause. Account data (`m.direct`, push rules, widgets, terms) is written by PUTting the whole object. A client that writes from a stale or failed read overwrites everything other devices added. Element X Android wrote `m.direct` without a successful GET of the latest value, wiping DM rooms across users' accounts from September 2023 (matrix-rust-sdk#3410, server logs implicated Element X; element-meta#2035), and also clobbered the DM list when the previous `m.direct` failed to deserialize (matrix-rust-sdk#3634, #3770). In 2019 React SDK overwrote the agreed-terms list instead of appending (matrix-react-sdk#3388).

Triggers. Account data not yet received at startup; malformed account data from another client; two devices updating concurrently; offline writes.

Affected. matrix-rust-sdk/Element X 2023 to 2024, matrix-react-sdk 2019.

Evidence:
- https://github.com/matrix-org/matrix-rust-sdk/issues/3410
- https://github.com/element-hq/element-meta/issues/2035
- https://github.com/matrix-org/matrix-rust-sdk/pull/3634
- https://github.com/matrix-org/matrix-rust-sdk/issues/3770
- https://github.com/matrix-org/matrix-react-sdk/pull/3388

Classification: local (write-path discipline), but it must be a shared primitive, not per call site.

Invariant. Any read-modify-write of account data uses one helper that (1) requires the latest value from sync or a successful GET in this session, (2) refuses to write if the current value failed to decode (preserving unknown content verbatim instead), (3) applies a minimal merge, and (4) re-reads after write. Unknown keys and malformed entries survive round trips.

Regression test. nio sets `m.direct` with 20 entries including one malformed key. Fabric starts with sync deliberately delayed (proxy holds account data) and the user starts a new DM. Assert Fabric's PUT contains all 21 entries (or Fabric waits), and the malformed entry is preserved.

---

## 14. Initial or catch-up sync can never complete for large accounts

Symptom. Endless spinner on first login or after a long absence; "504 Gateway Timeout"; the same initial sync restarted again and again.

Root cause. The client used a fixed total request timeout and aborted responses that were still downloading, or treated proxy 504s as fatal; the server can take longer to serialize a large initial sync than clients wait, though it caches the result for a retry. Element Web knifed initial syncs mid-download on 3G (element-web#2737, 2016); Element iOS showed ugly 504s instead of retrying (element-ios#734), waited 10 s between retries (element-ios#2021), and retried on fatal errors (element-ios#7115); matrix-ios-sdk timed out after 120 s for 1,020 rooms (matrix-ios-sdk#1403, #1402); Synapse documents that a large initial sync "may never complete" (synapse#11611); Hydrogen had to make syncs over 30 s work (hydrogen-web#23).

Triggers. Large accounts, slow links, reverse proxies with short timeouts, server under load or regressed (synapse#18738).

Affected. element-web 2016 to 2018, element-ios 2016 to 2022, matrix-ios-sdk 2022, synapse ongoing.

Evidence:
- https://github.com/element-hq/element-web/issues/2737
- https://github.com/element-hq/element-ios/issues/734
- https://github.com/matrix-org/matrix-ios-sdk/issues/1403
- https://github.com/element-hq/synapse/issues/11611
- https://github.com/element-hq/hydrogen-web/issues/23
- https://github.com/element-hq/element-ios/pull/7115

Classification: local (request policy), but it interacts with the sync engine contract. The startup report covers perceived latency.

Invariant. Sync requests use an inactivity timeout (no bytes for X seconds), not a total timeout; 502/503/504 on sync are transient and retried with the same `since` (letting the server serve its cached result); the response is streamed to disk/decoder rather than buffered. Initial sync uses a filter that keeps the response small (lazy members, small timeline limit).

Regression test. Proxy throttles the sync body to 20 KB/s for a 5 MB initial sync: assert completion. Proxy returns 504 three times then the real response: assert one successful commit and no client-side abort.
