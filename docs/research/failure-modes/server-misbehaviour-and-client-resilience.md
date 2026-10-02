# Server misbehaviour and client resilience: failure modes

Domain: server-misbehaviour-and-client-resilience. Group: sync-timeline.

This report covers what homeservers (Synapse, the sliding sync proxy, Conduit, conduwuit, tuwunel, Dendrite) and the infrastructure in front of them (reverse proxies, CDNs) actually send to clients, where that differs from what clients assumed, and how Element's clients failed when it did. Fabric is tested against tuwunel, a Conduit-family server, so the Conduit and Dendrite findings are directly relevant: several Element behaviours only worked because Synapse happened not to exercise a part of the spec.

## Overview

The digest matched 17,742 items, but that number is inflated. The domain's patterns are broad (any 5xx status, "clock", "duplicate event", server names), and they match many bot-filed "Flaky playwright test" issues with hundreds of comments, which dominate the digest's top-by-signal list. The counts below show where people talk about servers, not where servers misbehaved; the failure modes were built from targeted searches.

By repo: element-web 7,143, matrix-react-sdk 1,852, element-android 1,690, element-ios 1,318, synapse 1,032, matrix-rust-sdk 811, element-x-android 810, element-x-ios 778, matrix-js-sdk 396, riot-android 386, element-call 293, element-meta 228, element-desktop 207, matrix-authentication-service 203, matrix-ios-sdk 186, hydrogen-web 145, sydent 115, sliding-sync 82, sygnal 55, vodozemac 11, matrix-rust-components-swift 1.

By year: 2015 23, 2016 340, 2017 818, 2018 701, 2019 1,436, 2020 1,951, 2021 2,370, 2022 3,000, 2023 2,450, 2024 1,708, 2025 1,690, 2026 1,255.

What the targeted searches show:

- Clients encoded Synapse's incidental behaviour as protocol: arrays always present, `end` always present in `/messages`, redundant member events always included, lazy loading disabled on gappy syncs, a particular `/relations` order. Conduit and Dendrite users found each assumption (2020 to 2024), and each was patched individually.
- Strict decoding: one invalid identifier or malformed event anywhere in a sync response stopped sync permanently (Element X 2023), cascaded through a batch (sliding sync proxy 2023), or corrupted stored state (Rust SDK 2023). Fixes in 2025 to 2026 moved towards per-event leniency.
- `/sync` itself has semantic quirks a client must survive: the same room in two membership sections, events delivered twice, old events delivered as new, stale OTK counts, state that is not current state, sliding sync connections that expire.
- Federation makes history arrive late or not at all; `/messages` returns empty pages for hours or errors from remote servers.
- Error handling and retry policy were decided per call site; HTML error bodies from CDNs, 429s and 5xx were misclassified as late as 2026.
- State resets (server recomputing old state) remain open in Synapse since 2016, and clients have no recovery path beyond "clear cache".

Failure modes are ordered by severity times frequency.

---

## 1. One malformed item poisons sync, a room or the store (strict decoding)

Symptom. "Element X will never sync again" after receiving a user ID with invalid characters; a busy sync loop because one mxid in `device_lists.changed` exceeded 255 bytes; a whole timeline block dropped because one event lacked a `type`; the entire room crashing because of one invalid event; stored state returning events of the wrong type; the DM list wiped because `m.direct` contained one malformed key.

Root cause. The response was decoded as one strongly typed value, so any element failing validation failed the whole response, or batch processing assumed every element decoded:

- Element X 2023: invalid UTF-8 mxid in `extensions.e2ee.device_lists.left` made deserialization of the whole sliding sync response fail, forever (element-x-ios#761, S-Critical: "We should uphold Postel's Law. Invalid mxids should not DoS EX"); same with "ID exceeds 255 bytes" (matrix-rust-sdk#1973), which also became a busy loop.
- Rust SDK 2023: `deserialize_events` used `filter_map`, so a failed event shifted indices, and `zip` paired serialized and deserialized events wrongly, persisting state events under the wrong types (matrix-rust-sdk#2244, "Fix deserialization failure leading to database corruption").
- Rust SDK 2026: state events that fail to deserialize were ignored, making local state differ from the server's; the fix deserializes `type` and `state_key` first and always updates the state map, because "a homeserver MUST accept any event from another server that passes the authorization rules, which check only a handful of fields" (matrix-rust-sdk#6055).
- Sliding sync proxy 2023: "Receiving malformed events should not cascade fail timeline processing" (sliding-sync#223), events with `""` type rejected (sliding-sync#263), malformed read receipts (sliding-sync#259).
- Element Web 2025: "Fix invalid events crashing entire room rather than just their tile" (element-web#31256); Hydrogen 2020: an image with no `content.url` threw and blocked about 10 messages from rendering (hydrogen-web#17).
- Element X: an event body that could not be parsed rendered as an error tile (element-x-ios#465); `m.direct` with an invalid key failed to decode, then was overwritten (matrix-rust-sdk#3770, #3634, #3410).

Triggers. Federation from servers with weak validation, bridges, old room versions, spam with crafted IDs, other clients writing malformed account data.

Affected. matrix-rust-sdk and Element X 2023 to 2026, sliding-sync proxy 2023, element-web 2025, hydrogen-web 2020.

Fix history and recurrence. Patched per field for three years in the Rust SDK; the 2026 state-event fix is a design statement that should have been the starting point.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/761
- https://github.com/matrix-org/matrix-rust-sdk/issues/1973
- https://github.com/matrix-org/matrix-rust-sdk/pull/2244
- https://github.com/matrix-org/matrix-rust-sdk/pull/6055
- https://github.com/matrix-org/sliding-sync/issues/223
- https://github.com/matrix-org/sliding-sync/issues/263
- https://github.com/element-hq/element-web/pull/31256
- https://github.com/element-hq/hydrogen-web/issues/17
- https://github.com/matrix-org/matrix-rust-sdk/issues/3770

Classification: ARCHITECTURAL (decoding layer). This is the main tension with Fabric's "type safety ingrained throughout" requirement and must be designed, not patched.

Invariant. Decoding is two-level. The envelope (sync response sections, room IDs, positions) is decoded leniently with per-element isolation: each event, receipt, account-data item, device-list entry and to-device message is kept as raw JSON plus a typed view decoded on demand. A failure to decode an element produces a typed "invalid" value that is stored, logged once (privacy-safe) and rendered as an inert placeholder; it never fails the batch or shifts other elements. State events always update the state map by (type, state_key) even if their content is invalid, and the invalid content means "treated as absent" per spec. Identifiers have validated newtypes, but parsing failure is a value (`Result` per element), not a thrown batch error.

Regression test (malformed responses via proxy). Inject into a live sync: a 300-byte mxid in `device_lists.changed`; an event with no `type`; a state event `m.room.power_levels` with `users: "nope"`; an `m.room.message` with `content.body` as a number; an `m.direct` with a key that is not a user ID; a read receipt with a string where an object is expected. Assert sync continues, every other event in the batch is stored and shown, the invalid power levels are treated as absent per spec, and a subsequent `m.direct` update from Fabric preserves the malformed key verbatim.

---

## 2. Spec-optional fields treated as required; Synapse quirks treated as spec

Symptom (each on Conduit, conduwuit or Dendrite unless noted). Back-pagination repeating the timeline forever; no one-time keys ever uploaded so all messages UTD (on Synapse after a change); search crashing on no results; avatars and names missing when scrolling up; encrypted messages undecryptable because the member list was stale; sync crashing on `null` lists; Element Web on the Rust stack unable to send encrypted messages; threads not updating; thread messages in reverse order; registration failing.

Root cause. Clients were developed and tested against Synapse and depended on behaviour the spec does not require:

- `end` omitted in `/messages` when there is nothing more, per spec; Element Android looped (element-android#5166, fix element-android#5168).
- `device_one_time_keys_count` omitted when zero: Synapse started omitting it in 2021 and Element Android only updated its count when the section was present, so new sessions never uploaded OTKs (element-android#3725, S-Critical).
- `results` absent in `/search` when empty (element-web#15484); `null` instead of `[]` for event lists in Dendrite (element-android#2665); Dendrite sending `null` conditions in push rules (element-web#21305).
- Redundant member events: Element Web relied on them without requesting `include_redundant_members`, so Conduit pages lacked profiles (element-web#21034, element-android#3417).
- Lazy loading on incremental syncs: Element Web only worked because Synapse disables it on gappy syncs (element-web#7211 comment, element-web#27285); see the sync report, mode 5.
- Transaction IDs: Element Android reused one ID across different to-device requests; Conduit deduplicated them as the spec allows and dropped the messages (element-android#3589, element-android#3183).
- Others: Element Web R unable to send on Dendrite/Conduit (element-web#26566), threads on Conduit not updating (element-web#25875), thread order reversed on conduwuit (element-web#27664), Element X "leave room" broken on Conduit (element-x-ios#1122), registration not spec compliant (element-ios#5510).

Triggers. Any server other than Synapse; Synapse version changes; empty results.

Affected. element-android 2021 to 2022, element-web 2020 to 2024, element-ios 2022, Element X iOS 2023.

Fix history. One patch per field; Element Android asked for a multi-server test matrix in 2022 (element-android#5496, open); Element Web added periodic Playwright runs against Dendrite in 2025 (element-web#28888).

Evidence:
- https://github.com/element-hq/element-android/pull/5168
- https://github.com/element-hq/element-android/issues/3725
- https://github.com/element-hq/element-web/issues/15484
- https://github.com/element-hq/element-android/pull/2665
- https://github.com/element-hq/element-web/issues/21034
- https://github.com/element-hq/element-web/issues/27285
- https://github.com/element-hq/element-android/issues/3589
- https://github.com/element-hq/element-web/issues/26566
- https://github.com/element-hq/element-web/issues/27664
- https://github.com/element-hq/element-android/issues/5496

Classification: ARCHITECTURAL (decoding conventions and test strategy).

Invariant. Every response type is modelled from the spec's OpenAPI definitions (available in `.tools/matrix-spec`): fields not marked required are optional, absent collections decode as empty, absent counters decode as "unchanged" or zero exactly as the spec defines, and `null` is accepted wherever JSON allows it for an optional field. No code path depends on a field the spec does not require. Requests opt into optional server behaviour explicitly (for example `include_redundant_members`, lazy-loading filters) rather than relying on defaults.

Regression test. Primary suite runs against tuwunel. A "minimal server" proxy profile rewrites tuwunel responses to the spec minimum (drops optional fields, converts empty arrays to absent, omits `end` at room start, omits `device_one_time_keys_count` when zero) and the whole sync, pagination, crypto and search suite must pass under it. A second profile replays recorded Synapse shapes.

---

## 3. `/sync` semantic quirks a client must survive

Symptom. A room stuck as "left" after being kicked and reinvited; ghost notifications and month-old events duplicated as new; very old messages appearing in the live timeline; OTK counts that are 30 seconds stale, causing unnecessary uploads or "OTK already exists" errors; sync tokens that never advance; a leave event missing from `state_after`.

Root cause. Server behaviours that are legal, buggy or underspecified:

- The same room in both `rooms.leave` and `rooms.invite` when kicked and reinvited between syncs; js-sdk applied invite then leave (synapse#14683).
- Events sent twice down `/sync` and to appservices, producing ghost notifications and resurfaced old events (synapse#14539).
- `get_missing_events` results delivered in the live timeline (element-meta#1491, open since 2016).
- Synapse returns a cached 30-second-old response and token when nothing happened, so OTK counts reflect state before an upload that happened in between (synapse#17491).
- Sync tokens that return no new content and never advance (synapse#20080, matrix.org, 2026); `/sync` returning immediately in a tight loop (synapse#15824).
- `/sync` `state` not equal to current state for forked DAGs (synapse#16940), omitted with filters (synapse#16928); `state_after` missing the leave event (synapse#18793) and hero members (synapse#19455).
- Sync stripping `room_id` from nested events (element-web#22094, see the relations report, mode 10).

Triggers. Membership churn while offline, federation catch-up, idle accounts, worker deployments, servers upgrading.

Affected. synapse 2016 to 2026 (issues transferred in 2023), clients processing them: element-web, matrix-js-sdk, Element X.

Evidence:
- https://github.com/element-hq/synapse/issues/14683
- https://github.com/element-hq/synapse/issues/14539
- https://github.com/element-hq/element-meta/issues/1491
- https://github.com/element-hq/synapse/issues/17491
- https://github.com/element-hq/synapse/issues/20080
- https://github.com/element-hq/synapse/issues/15824
- https://github.com/element-hq/synapse/issues/16940
- https://github.com/element-hq/synapse/issues/18793

Classification: ARCHITECTURAL (sync ingestion rules). Many of these are covered by invariants elsewhere; this mode collects the server-facing contract.

Invariant. Ingestion rules, each with a test: (1) all inserts are idempotent by event ID, and a duplicate event never re-notifies; (2) when a room appears in several membership sections, the section with the highest-position membership event wins; (3) events arriving live whose topological position is far in the past are inserted by server order and never notify; (4) OTK counts in sync are advisory, and uploads are driven by the count returned from `/keys/upload`; (5) a position that does not advance for several consecutive responses triggers backoff and, eventually, a logged fault; (6) state comes from `state_after` when present (sync report, mode 6).

Regression test (proxy). Script: a sync with room R in both `leave` (kick, position 10) and `invite` (position 12): assert R is an invite. Deliver the same event twice in consecutive syncs: assert one item and one notification. Deliver an event with `origin_server_ts` a year old in the live timeline: assert no notification and correct placement. Return the same `next_batch` ten times: assert bounded request rate.

---

## 4. Server state resets and rollbacks

Symptom. Rooms vanishing from the list or reappearing as joined after leaving; 1,500 members suddenly gone and the room behaving as invite-only; old join rules or power levels back in force; display names from months ago; encryption apparently disabled; the sliding sync proxy unable to recover even after a fresh initial sync.

Root cause. A server recomputes room state incorrectly (state resolution bugs, missing auth events, unknown `prev_events`) and sends old state down `/sync` as if new. It has happened in v1, v2 and v10 rooms: synapse#16825 (room version 10, 2024), #8629, #16629, #15987, #13711, #14481 (GrapheneOS room lost about 1,500 members), #19970 (2026, triggered by unknown `prev_events` from a conduwuit-family bug), and Synapse's own documentation work (synapse#19113). Clients cannot distinguish a reset from a real change. The proxy illustrates the trap: it "doesn't know [the old state] is old ... and treats this as new", then ignores the correct state from a later initial sync because it has "already seen it" (sliding-sync#412). Sliding sync's `$LAZY` membership misses membership reverted by a reset because it only looks at the timeline (synapse#18782). Element Android defended encryption against resets by remembering that a room was once encrypted (element-android#5136); Element Web asked for client-side reset detection (element-web#20394); clients have treated redaction of `m.room.encryption` as disabling encryption (element-meta#1501).

Triggers. Federation with buggy or malicious servers, netsplits, room upgrades (element-web#8136 "Upgrading a room is an easy way to desync state from the server"), conduwuit-family storage bugs.

Affected. synapse 2016 to 2026, sliding-sync proxy 2024, element-web 2019 to 2022, element-android 2022.

Evidence:
- https://github.com/element-hq/synapse/issues/16825
- https://github.com/element-hq/synapse/issues/14481
- https://github.com/element-hq/synapse/issues/19970
- https://github.com/matrix-org/sliding-sync/issues/412
- https://github.com/element-hq/synapse/issues/18782
- https://github.com/element-hq/element-android/pull/5136
- https://github.com/element-hq/element-web/issues/20394
- https://github.com/element-hq/element-meta/issues/1501
- https://github.com/element-hq/element-web/issues/8136

Classification: ARCHITECTURAL for two parts (monotonic security state; wholesale state replacement), local for detection heuristics.

Invariant. (1) Security-relevant room properties are monotonic on the client: once a room has a valid `m.room.encryption`, Fabric never sends plaintext there, whatever later state, redaction or reset says; a downgrade is surfaced as a warning. (2) The client never "refuses to update because it has already seen it": the latest authoritative state from the server replaces local state wholesale (sync report, mode 6), so recovery after the server fixes itself is automatic. (3) A room-level "refresh state" (full `/state`) is available and runs after detected anomalies (own membership flipping without a membership event in the timeline, encryption downgrade).

Regression test (proxy). Deliver via `state_after` an older `m.room.encryption`-less state for an encrypted room, plus older power levels. Assert Fabric still encrypts, shows a warning, and a subsequent correct `state_after` restores the power levels. Deliver a state where Fabric's own membership is `leave` with no timeline event; assert Fabric verifies with `/state` before removing the room.

---

## 5. Error responses misclassified; non-JSON and proxy errors

Symptom. Element X permanently "Offline" after one 500 with a non-JSON body; spinning forever on an initial sync because a reverse proxy returned 404 for sliding sync; a Cloudflare 520 HTML page treated as permanent, wedging messages; a 403 from one room making all of `/sync` fail repeatedly; `/messages` passing through a remote server's 403 as a local failure; "Your Element is misconfigured" when the default homeserver was merely unreachable.

Root cause. Errors were classified by trying to parse a Matrix error body and by per-call-site rules:

- element-x-android#5756 (2025): "[500] <non-json bytes>" led to a persistent offline state that never recovered.
- element-x-ios#1701: Element X did not check that sliding sync proxy responses were 2xx and waited forever.
- matrix-rust-sdk#6843 (2026): HTTP 520 HTML classified unrecoverable; queue wedged and reordered (sending report, mode 3).
- element-web#3079 (2017): `/sync` repeatedly 403 because the server could not handle one room.
- synapse#3736: `/messages` returns the remote server's 4xx when backfill fails, confusing clients into treating pagination as failed.
- element-web#11154 (Z-Chronic, 2019 to 2021): unreachable default homeserver produced a fatal "misconfigured" error instead of a retry.
- element-web#3336 (2017): `/versions` succeeding but `/sync` failing showed no disconnected indicator.
- hydrogen-web#48: sync halted on 429 or 500.

Triggers. Reverse proxies (nginx, Caddy), CDNs (Cloudflare 52x pages), server restarts and upgrades, maintenance pages, captive portals returning 200 HTML.

Affected. element-web 2017 to 2021, hydrogen-web 2020, Element X 2023 to 2026, synapse ongoing.

Evidence:
- https://github.com/element-hq/element-x-android/issues/5756
- https://github.com/element-hq/element-x-ios/issues/1701
- https://github.com/matrix-org/matrix-rust-sdk/pull/6843
- https://github.com/element-hq/element-web/issues/3079
- https://github.com/element-hq/synapse/issues/3736
- https://github.com/element-hq/element-web/issues/11154
- https://github.com/element-hq/element-web/issues/3336
- https://github.com/element-hq/hydrogen-web/issues/48

Classification: ARCHITECTURAL (one error model for the whole client).

Invariant. One error type for every request: transport (DNS, TLS, reset, timeout), HTTP status, optional Matrix errcode, optional `retry_after`. Classification depends on status and errcode only, never on whether the body parsed. 5xx (including 52x) and unknown statuses are transient; 2xx with a non-JSON or wrong-shape body is transient for idempotent reads (captive portals) and reported as a fault; 401 goes to the auth layer; 429 is rate-limited. "Offline" is shown only for transport failures, and every state has a retry path.

Regression test (proxy). Cycle `/sync` through: 500 with an HTML body, 502 empty, 520 Cloudflare page, 200 with HTML, 404 on the sync path, connection reset, then success. Assert Fabric recovers after each, never reaches a terminal state, and the UI shows "server error, retrying" (not "offline") for the HTTP cases.

---

## 6. Rate limiting not honoured or not retried

Symptom. Space creation failing with `M_LIMIT_EXCEEDED`; rooms not added to a space and no error shown; redactions failing during moderation; the Android send worker stuck after a 429; OTK claims to remote servers failing with backoffs, causing UTDs for 40 minutes.

Root cause. 429 handling was missing or inconsistent: Element Android's send worker stuck on 429 (element-android#462, 2019) and later had to avoid auto-retrying long delays (element-android#4995); Element Web did not retry space additions (element-web#16891) or redactions (element-web#5898), and private space creation broke on a server rate-limit change (element-web#23620, S-Critical); Element X added 429 retries only in 2026 (element-x-ios#5022, element-x-android#6119). Federation-level backoff surfaced to clients as `/keys/claim` failures ("Not ready for retry") and UTDs (synapse#17267); Element Web abandoned OTK claims after 10 s and never retried, permanently breaking E2EE to users on slow servers (element-web#24138, S-Critical, Z-Chronic). Hydrogen proposed a central scheduler for all endpoints with prioritization (hydrogen-web#106).

Triggers. Bulk operations (spaces, moderation), new accounts with strict limits, large encrypted rooms, federation backoff.

Affected. element-android 2019 to 2022, element-web 2018 to 2023, hydrogen-web 2020, Element X 2026, synapse 2024.

Evidence:
- https://github.com/element-hq/element-android/issues/462
- https://github.com/element-hq/element-web/issues/16891
- https://github.com/element-hq/element-web/issues/23620
- https://github.com/element-hq/element-x-ios/pull/5022
- https://github.com/element-hq/synapse/issues/17267
- https://github.com/element-hq/element-web/issues/24138
- https://github.com/element-hq/hydrogen-web/issues/106
- https://github.com/element-hq/element-web/issues/5898

Classification: ARCHITECTURAL (central request scheduler), cheap if decided up front.

Invariant. All requests go through one scheduler that honours `retry_after_ms` and `Retry-After` per endpoint class, prioritizes user-visible work (the visible room's send and pagination) over background work, retries rate-limited and transient failures for idempotent or transaction-ID-protected requests, and reports partial failures of multi-step operations (space children, bulk redactions) per item. Per-recipient failures inside `/keys/claim` or `/keys/query` responses (`failures` map) are retried later for those servers only.

Regression test (proxy). Return 429 with `retry_after_ms: 1500` to the third of ten space-child additions and to a redaction; assert Fabric waits at least 1.5 s, completes all ten, and reports nothing as failed. Return `failures` for one server in `/keys/claim`; assert the claim is retried for that server and the message key is eventually shared (verified by a nio device on that "server" decrypting, using a proxy-simulated second server name).

---

## 7. Federation lag, backfill gaps and `/messages` pathologies

Symptom. History missing after joining or rejoining a federated room until someone sends another message; only about 100 messages visible after an invite; back-pagination that returns empty pages for hours; pagination failing with "Host not in room"; blank unredacted events in redaction-heavy rooms; scrollback stuck forever in rooms without shared history.

Root cause. History is pulled from other servers on demand, and Synapse's backfill has many limits: no backfill on rejoin (synapse#15717), hard-coded `limit=100` (synapse#19153), backfill skipped when the earliest known event is a redaction (synapse#13675), pagination failing if a backfill request goes to a server with outdated state (synapse#12490), empty chunks with advancing tokens through private history (synapse#13128), read-after-write gaps between workers after backfill (synapse#14211), blank events in redaction-heavy rooms (synapse#5950), redaction floods breaking low-limit `/messages` (synapse#18492). Clients saw it as missing history (matrix-js-sdk#4374: history only appeared after another message triggered federation) and as stuck pagination (element-web#1204, 2016).

Triggers. Federated rooms, small homeservers alone in a room, rejoining after leave, history visibility boundaries, moderation bots.

Affected. synapse (2016 onwards; transferred issues dated 2023), matrix-js-sdk 2024, element-web 2016.

Evidence:
- https://github.com/element-hq/synapse/issues/15717
- https://github.com/element-hq/synapse/issues/19153
- https://github.com/element-hq/synapse/issues/13675
- https://github.com/element-hq/synapse/issues/12490
- https://github.com/element-hq/synapse/issues/13128
- https://github.com/element-hq/synapse/issues/5950
- https://github.com/matrix-org/matrix-js-sdk/issues/4374
- https://github.com/element-hq/element-web/issues/1204

Classification: local on the client (pagination contract in the timeline report, mode 4), plus product handling of "history not available yet".

Invariant. Pagination results are never assumed complete or final: empty pages continue (with budget), errors retry later and do not mark the start of the room, and a gap that could not be filled stays a gap with a "couldn't load, retry" affordance. When the server later delivers events into a known gap (backfill arriving via a later pagination), they are merged in place.

Regression test. tuwunel has no federation, so use a proxy: make `/messages` return 15 empty pages with advancing tokens, then a 403 `M_FORBIDDEN` "Host not in room" once, then real events. Assert Fabric shows loading, then a retryable error, then the events, without ever declaring the room's start.

---

## 8. Writes not immediately visible: read-after-write inconsistency

Symptom. The first message in a newly created DM fails or is encrypted only for your own device; messages fail after joining from a peek; verification fails when no DM exists yet; settings appear to revert after saving (no local echo of state).

Root cause. Clients assumed that once a write API returned, sync (or other workers) already reflected it. Synapse explicitly lacks read-after-write consistency between workers in some paths (synapse#14211), and clients acted on stale membership and state: element-x-ios#1275 (S-Critical, Frequent), element-x-ios#1093, element-web#937, element-web#23819, element-web#24831. The Rust SDK added a mechanism so API calls return only after the effect is synced (matrix-rust-sdk#868). Riot did no local echo for state events, so settings looked unchanged until sync (element-meta#1232); Element Web room settings fields reset while editing because sync overwrote them (element-web#6019, X-Regression).

Triggers. Create then send, join then send, change settings then read, worker deployments, slow sync.

Affected. element-web 2016 to 2023, Element X 2023, synapse ongoing.

Evidence:
- https://github.com/element-hq/synapse/issues/14211
- https://github.com/element-hq/element-x-ios/issues/1275
- https://github.com/element-hq/element-web/issues/937
- https://github.com/matrix-org/matrix-rust-sdk/pull/868
- https://github.com/element-hq/element-meta/issues/1232
- https://github.com/element-hq/element-web/issues/6019

Classification: ARCHITECTURAL (operation sequencing). The sending report's mode 12 is the send-specific case.

Invariant. Every mutating operation returns a handle that resolves when its effect is observed in the store (via sync or a targeted read), with a timeout and a visible pending state. Dependent operations (send after create or join, encrypt after membership change) wait on that handle. State changes show a local echo marked pending and are reconciled with the server value without clobbering in-progress edits.

Regression test. Proxy delays sync by 3 s after `createRoom` and after `join`. Fabric creates an encrypted DM with nio and sends immediately; joins a room and sends immediately. Assert both messages decrypt for nio and Fabric never encrypted for an incomplete recipient set. Change the room topic while the proxy delays sync; assert the settings field shows the new value as pending, not the old value.

---

## 9. Duplicate data from the server breaking storage constraints

Symptom. "Sync failed because of ConstraintError: Unable to add key to index 'byEventId'" and sync bricked; unique constraint failures in the event cache; holes in the room list from duplicate room IDs; duplicate timeline items.

Root cause. Servers (and proxies) can return the same event or room more than once, in one response or across responses, and stores enforced uniqueness by aborting: Hydrogen's sync transaction aborted on a duplicate event ID and every later sync failed the same way (hydrogen-web#50, #340); the Rust event cache hit unique constraints on gaps and chunk positions (matrix-rust-sdk#4785, #4995); sliding sync returned duplicate room IDs, producing holes (element-x-ios#1157); Synapse sent events twice down `/sync` (synapse#14539).

Triggers. Server bugs, proxy caches, overlapping sync and pagination, restarts mid-transaction.

Affected. hydrogen-web 2020 to 2021, Element X 2023, matrix-rust-sdk 2025, synapse 2023.

Evidence:
- https://github.com/element-hq/hydrogen-web/issues/50
- https://github.com/element-hq/hydrogen-web/issues/340
- https://github.com/matrix-org/matrix-rust-sdk/issues/4785
- https://github.com/matrix-org/matrix-rust-sdk/issues/4995
- https://github.com/element-hq/element-x-ios/issues/1157
- https://github.com/element-hq/synapse/issues/14539

Classification: ARCHITECTURAL (storage write semantics).

Invariant. Every write in sync ingestion is an upsert keyed by natural identity (event ID, room ID, (room, type, state_key)), and duplicates within one response are collapsed before writing. Database constraints exist to catch Fabric bugs (logged as faults), not to reject server data; a constraint failure on one item never aborts the batch.

Regression test (proxy). Deliver a sync with the same event twice in one timeline, the same room twice in a list, and an event already stored from pagination. Assert one stored copy each, the batch commits, and the next sync proceeds.

---

## 10. Clock skew and timestamp trust

Symptom. Sliding sync looping fast on TLS "certificate not valid yet" because the device clock was two days behind; QR sign-in failing because the server's clock is a minute slow; token refresh timing wrong; events from the future sorting above everything; thread messages dropped because their timestamps disagreed with arrival order; group call memberships expiring early.

Root cause. Code used absolute timestamps from another clock: the HTTP `Expires` header compared with the local clock in MSC4108 login (matrix-js-sdk#5141, S-Critical), MAS `expires_at` instead of `expires_in` (matrix-authentication-service#4224), call membership expiry with clock-skew adjustment (matrix-js-sdk#4340), `origin_server_ts` used for ordering (matrix-js-sdk#3325, element-web#26254) or trusted for "latest event" timestamps when it can be set to year 2100 (matrix-rust-sdk#5648). A wrong device clock broke TLS validation and the retry loop had no backoff (matrix-rust-sdk#2050).

Triggers. Devices with wrong clocks, VMs after resume, servers with drifting clocks, bridges, malicious senders.

Affected. matrix-js-sdk 2023 to 2026, matrix-rust-sdk 2023 to 2025, MAS 2025.

Evidence:
- https://github.com/matrix-org/matrix-js-sdk/issues/5141
- https://github.com/element-hq/matrix-authentication-service/issues/4224
- https://github.com/matrix-org/matrix-js-sdk/pull/4340
- https://github.com/matrix-org/matrix-js-sdk/issues/3325
- https://github.com/matrix-org/matrix-rust-sdk/pull/5648
- https://github.com/matrix-org/matrix-rust-sdk/issues/2050

Classification: ARCHITECTURAL (time handling convention).

Invariant. Durations from the server are relative (`expires_in`, `retry_after_ms`, `age`) and are converted using a monotonic clock at receipt; absolute server timestamps are never compared with the local wall clock for correctness decisions. `origin_server_ts` is display-only and clamped to now. TLS failures that indicate a local clock problem are reported to the user as such, with backoff.

Regression test (clock skew, fault injection). Run Fabric with its wall clock offset by plus and minus 2 days (inject a clock provider in tests): token refresh, rate-limit waits, typing and call expiry, notification ordering and timeline order all behave identically. Proxy rewrites `origin_server_ts` to the year 2100 on one event: assert it does not jump to the top of the room list or pin above newer events.

---

## 11. Sliding sync server and proxy defects

Symptom. Rooms not sent at all to new logins after leave and rejoin; slow full resends after a server restart; bandwidth burned on obsolete fields; the proxy delivering stale history and no to-device events after OIDC token expiry; 17 minutes until a new device received its first to-device message; the proxy stealing to-device messages when merely contacted.

Root cause. Sliding sync added server-side state with separate sources of truth: Synapse kept a stale `forgotten` flag in denormalized snapshot tables (synapse#17781, fixed in #17835, "downside of having two sources of truth"); unknown connection tokens after restart made Synapse resend everything from scratch until it reset the connection (synapse#17529); obsolete `ops` fields wasted bandwidth (synapse#18517); the proxy did not restart pollers after OIDC token expiry, silently serving stale data and no to-device events (sliding-sync#287); the proxy took 17 minutes to deliver to-device to a new login (sliding-sync#17); contacting the proxy started a poller that consumed to-device messages (element-web#27426); portdb failing once sliding sync tables existed (synapse#18053, S-Critical).

Triggers. Sliding sync usage, server restarts, token expiry, leave and rejoin, migrations.

Affected. sliding-sync proxy 2022 to 2024, synapse 2024 to 2025.

Evidence:
- https://github.com/element-hq/synapse/issues/17781
- https://github.com/element-hq/synapse/pull/17835
- https://github.com/element-hq/synapse/pull/17529
- https://github.com/element-hq/synapse/issues/18517
- https://github.com/matrix-org/sliding-sync/issues/287
- https://github.com/matrix-org/sliding-sync/issues/17
- https://github.com/element-hq/element-web/issues/27426

Classification: ARCHITECTURAL (choice of sync protocol and fallback). Client-side handling is in the sync report, mode 12.

Invariant. Fabric's sync layer can run on classic `/sync` and on simplified sliding sync behind the same contract, chosen by capability detection, and can fall back from sliding sync to classic sync on persistent server-side failure without data loss (positions per protocol, to-device continuity preserved by draining one before starting the other). The test suite runs the full sync contract under both protocols against tuwunel.

Regression test. Run the sync, timeline and notification suites twice, once per protocol, against tuwunel. Add a protocol switch mid-run (classic to sliding and back) while nio sends room keys and messages; assert zero UTDs, no duplicates and no gaps.

---

## 12. Authentication edge cases surfacing from the server

Symptom. Random logouts with OIDC ("The provided access grant is invalid"), a loop of sync failing to restore the session, 401 on `/sync` after five idle minutes, soft logout after refresh when storage is unavailable, all clients unable to log in after a server upgrade.

Root cause. Token refresh races and server-side introspection failures look identical to revocation from the client's side: Element X Android logged users out when a refresh failed with `invalid_grant` and could loop afterwards (element-x-android#1153, S-Critical, Frequent); Element Web did not refresh before expiry with MAS (element-web#33039, S-Critical, 2026); refresh used where storage could not persist the rotated token, causing soft logout (element-web#21098); a Synapse upgrade broke token introspection for MAS, so sync timed out for every client (synapse#18659). The auth report covers this in depth; it is listed here because a resilient sync engine must not turn a transient auth-server failure into data loss or a logout.

Triggers. Concurrent requests during refresh, multiple processes sharing tokens (Fabric app and agent), server upgrades, clock skew (mode 10).

Affected. Element X Android 2023, element-web 2022 and 2026, synapse 2025.

Evidence:
- https://github.com/element-hq/element-x-android/issues/1153
- https://github.com/element-hq/element-web/issues/33039
- https://github.com/element-hq/element-web/issues/21098
- https://github.com/element-hq/synapse/issues/18659

Classification: ARCHITECTURAL (token ownership in a multi-process client).

Invariant. Exactly one component refreshes tokens, under the same cross-process lock as sync ownership; refresh is single-flight; the rotated refresh token is persisted before the new access token is used; a 401 with `soft_logout: true` or a failed refresh due to network or 5xx is retried and never wipes local data; only an explicit `invalid_grant` after a successful round trip to the auth server leads to logout, and even then the store is kept for re-login.

Regression test. Short access-token lifetime (tuwunel or MAS mock); run app and agent concurrently through 20 refresh cycles while the proxy injects a 503 from the token endpoint on one cycle and drops a refresh response on another. Assert no logout, no duplicate refresh, and sync continues.

---

## 13. Network transitions not detected; requests hang for a minute

Symptom. After switching Wi-Fi or waking, messages, uploads and sync sit stuck for 30 to 60 seconds; "Connection to the server has been lost" on `ERR_NETWORK_CHANGED`; sync taking minutes to resume in the morning.

Root cause. In-flight requests bound to a dead network path waited for TCP or HTTP timeouts, and clients did not react to reachability changes: element-x-ios#1211 ("App should rapidly notice when you switch networks"), element-web#22945 (`ERR_NETWORK_CHANGED`), element-web#27318 (minutes to start syncing after wake, X-Regression), riot-android#1172 ("Riot is stuck after network switching", 2017), riot-android#2125.

Triggers. Wi-Fi changes, VPN connect or disconnect, sleep and wake, captive portals.

Affected. riot-android 2017 to 2018, element-web 2022 to 2024, Element X iOS 2023.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/1211
- https://github.com/element-hq/element-web/issues/22945
- https://github.com/element-hq/element-web/issues/27318
- https://github.com/element-hq/riot-android/issues/1172
- https://github.com/element-hq/riot-android/issues/2125

Classification: local (networking layer); the networking report owns details.

Invariant. Fabric observes path changes (Network framework `NWPathMonitor`) and system wake (NSWorkspace notifications); on a change it cancels in-flight long-polls and retries idempotent requests immediately on the new path, resetting backoff. Long-poll requests use an inactivity timeout slightly above the server timeout.

Regression test (fault injection). Proxy silently blackholes an in-flight `/sync` (no RST) and the test signals a path change; assert a new sync starts within 2 s and a nio message arrives. Simulate sleep and wake (pause process 5 minutes); assert sync resumes within one request.

---

## 14. Join-time inconsistency: partial state, soft-failed first messages, slow joins

Symptom. Joining a large federated room takes minutes with no feedback; right after a federated DM is created, sending fails with 403 from `/members`; the first messages sent immediately after joining never reach other servers; the room is missing from sliding sync while its state resyncs; history does not load until the resync completes; a failed join leaves the server claiming you are in the room.

Root cause. "Faster joins" (partial-state joins) and federation timing mean the server's view of a room is incomplete for a while after joining, and endpoints behave differently during that window: Synapse can soft-fail events sent immediately after joining, so other servers never accept them (synapse#10066, S-Critical); `/members` returned 403 straight after creating a federated DM, which made Element Web refuse to send (synapse#16913); `/messages` blocks until the state resync completes (synapse#13504); large rooms can stay partial-state indefinitely because the `/state` response exceeds a size limit (synapse#15127, S-Critical); sliding sync excludes partial-state rooms when full state is required (synapse#17538); a failed partial join can leave state saying the user is in the room (synapse#17602); joining some large rooms locked up Synapse's main worker (synapse#16895). Element's UX for slow joins was raised as a design problem in 2020 (element-meta#1383, +15).

Triggers. Joining large federated rooms from small servers, creating federated DMs and sending immediately, joins that fail partway.

Affected. synapse 2021 to 2025 (transferred issues dated 2023), element-web and element-meta 2020 to 2024.

Evidence:
- https://github.com/element-hq/synapse/issues/10066
- https://github.com/element-hq/synapse/issues/16913
- https://github.com/element-hq/synapse/issues/13504
- https://github.com/element-hq/synapse/issues/15127
- https://github.com/element-hq/synapse/pull/17538
- https://github.com/element-hq/synapse/pull/17602
- https://github.com/element-hq/synapse/issues/16895
- https://github.com/element-hq/element-meta/issues/1383

Classification: local (join flow and send gating), built on modes 5 and 8 and the sync report's membership-completeness invariant.

Invariant. A join is a tracked operation with visible progress, a timeout and a retry; the room is shown as "joining" until Fabric observes its own join in sync. Sends in a just-joined room wait for the join to be observed; transient 403 or 5xx from membership endpoints in the first seconds after a join are retried with backoff before being surfaced. Membership for encryption is marked incomplete until a full member list has been fetched successfully.

Regression test (proxy). After `join` returns, make `/members` return 403 twice and delay the join's appearance in sync by 5 s; Fabric sends a message immediately. Assert the message is held as "waiting for join", then encrypted for the full member set and delivered (nio decrypts), and no error is shown unless the 403 persists past the retry budget.
