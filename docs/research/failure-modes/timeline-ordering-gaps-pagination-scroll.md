# Timeline ordering, gaps, pagination and scroll: failure modes

Domain: timeline-ordering-gaps-pagination-scroll. Group: sync-timeline.

This report covers the room timeline: how events are ordered, how unknown ranges (gaps) are represented and filled, how back and forward pagination terminate, and how the scroll position survives all of that. The sync report covers how gaps arise (limited syncs); the sending report covers local echo reconciliation; the relations report covers threads and aggregations.

## Overview

The digest matched 1,849 complaint items.

By repo: element-web 693, matrix-rust-sdk 187, element-x-ios 174, matrix-react-sdk 163, element-ios 138, element-android 101, element-x-android 94, synapse 89, matrix-js-sdk 64, riot-android 37, element-call 21, matrix-ios-sdk 19, element-meta 18, hydrogen-web 18, sliding-sync 13, element-desktop 9, matrix-authentication-service 8, sydent 2, sygnal 1.

By year: 2015 27, 2016 134, 2017 115, 2018 86, 2019 98, 2020 115, 2021 219, 2022 253, 2023 269, 2024 197, 2025 156, 2026 180.

What dominates and how it evolved:

- 2015 to 2019, Element Web: scroll jumps on pagination and image loads, pagination tight loops, "live timeline is no longer live" corruption from js-sdk's linked-timelines model, and jump-to-unread or permalinks landing in the wrong place. Element Web's scroll algorithm was rewritten in 2019 (the "BACAT" approach, element-web#8565) and still has an open epic in 2025 (element-web#29971).
- 2020 to 2022, mobile: Element Android duplicated and misplaced events (index mismatches in its Realm-backed chunks), Element iOS skipped one event per back-pagination, Conduit and Dendrite responses broke pagination assumptions.
- 2023 to 2026, Element X: the Rust SDK first cleared timelines on gaps (sync report, mode 3), then built a persistent event cache on a linked chunk with gap chunks (2024 to 2025). That redesign was right, but its first versions dropped gaps when flattening into the timeline (missing blocks), inserted overlapping pagination results in the wrong place (mangled order), panicked on order-tracker drift, and as late as September 2026 still had back-pagination loops. The project added cross-store uniqueness invariants only in August 2026 (matrix-rust-sdk#6872).

The pattern across all three generations: ordering and contiguity were derived from whatever happened to be in memory, updates between layers were expressed as indices, and concurrent operations (sync, pagination, reset, send) were not serialized per room.

Failure modes are ordered by severity times frequency.

---

## 1. Gaps not represented end to end, so whole blocks of history silently vanish

Symptom. "Large block of entirely missing messages", "messages 5 and 6 permanently missing short of a cache flush", "timeline missing a large number of messages" after returning to the app. No spinner, no way to load them, other devices show them.

Root cause. The storage layer knew about the gap, but some layer above it flattened the gap away, so nothing would ever paginate into it:

- Rust SDK, 2025: "Gaps between events are represented in the EventCache (it relies on the LinkedChunk which has been designed to represent gaps). However, because the Timeline has no way to represent gaps, gaps are removed: only events are kept ... That's why users were seeing missing messages in their Timeline" (matrix-rust-sdk#4632, fixing element-x-ios#3773 and #3769).
- Hydrogen, 2021: events loaded from storage to fill the viewport skipped over a gap, which then never got filled (hydrogen-web#224).
- Element X 2023: chunks missing after inactivity (element-x-ios#1787, #640; element-x-android#1076), fixed by verifying the pagination token before prepending (matrix-rust-sdk#2638), see mode 3.
- Element Web 2022 and 2024: "Most of the timeline is missing" (element-web#21432), "Large block of entirely missing messages" (element-web#27565, S-Critical, still open), sliding-sync proxy dropping messages sent in a burst during reconnect (sliding-sync#56).
- Element iOS 2021: messages sent while backgrounded missing after resume from a notification (element-ios#5282).
- Element X 2025: a gap blocks cached content behind it from being shown until the gap is filled by slow `/messages` calls, so the cache "feels flushed" (element-x-ios#3872).

Triggers. Limited syncs after backgrounding, cache lazy-loading in chunks, opening a room from a notification, burst sends across reconnect.

Affected. element-web 2016 (element-web#579) to 2024, hydrogen-web 2021, element-ios 2021, Element X iOS and Android 2023 to 2025.

Fix history and recurrence. Every generation reintroduced the problem when it added a new layer (Hydrogen fragments, js-sdk timeline windows, Rust event cache to timeline). The Rust fix made the timeline lazy-load chunk by chunk so it meets gaps as pagination boundaries.

Evidence:
- https://github.com/matrix-org/matrix-rust-sdk/pull/4632
- https://github.com/element-hq/element-x-ios/issues/3773
- https://github.com/element-hq/element-x-ios/issues/1787
- https://github.com/element-hq/hydrogen-web/issues/224
- https://github.com/element-hq/element-web/issues/27565
- https://github.com/element-hq/element-web/issues/21432
- https://github.com/matrix-org/sliding-sync/issues/56
- https://github.com/element-hq/element-x-ios/issues/3872
- https://github.com/element-hq/element-web/issues/579

Classification: ARCHITECTURAL (timeline data model and rendering pipeline).

Invariant. A gap is a first-class item in every layer, from storage to the view model. No layer may produce a contiguous sequence that spans a gap. The view model shows a gap as a loading row (or triggers pagination when it becomes visible) and never hides it. Cached events on the far side of a gap are displayable immediately, with the gap row between them.

Regression test. nio sends E1..E50 to room R; Fabric reads them. Fabric goes offline; nio sends E51..E150 (limited sync on reconnect returns E141..E150). Fabric reconnects, restarts (cold start from store), opens R. Assert the view model is [E1..E50, Gap, E141..E150] and that scrolling into the gap loads exactly E51..E140 in order with no duplicates.

---

## 2. Overlapping results spliced in the wrong place: mangled order

Symptom. History presented in out-of-order blocks ("older messages, then the latest message, then the very first messages"), today's messages before last week's, infinite scroll-jump loops while reading scrollback.

Root cause. When a back-pagination or sync batch partially overlapped events already stored, the merge logic kept duplicates in their old position and inserted only the new ones where the gap was:

- Rust SDK: sync gives [D,E,F] then an empty batch with token PB1; back-paginating from PB1 returns [A..F]; the cache replaced PB1 with only [A,B,C] after F, producing [D,E,F,A,B,C] (matrix-rust-sdk#4748, fixing #4746; Element X reports element-x-ios#3769, #3786, element-x-android#4425). The "drop the token if all events are duplicates" shortcut ignored ordering (matrix-rust-sdk#4563, open). Order tracker drift then panicked ("The chunk is not found", matrix-rust-sdk#5416, #5896), and unique-constraint failures appeared in the SQLite cache (matrix-rust-sdk#4785, #4995). In August 2026 the SDK finally enforced, by integration tests across all store backends, that an event occupies one position and a position holds one event (matrix-rust-sdk#6872).
- js-sdk (2017 to 2019): its model is a set of linked timelines joined when an event is found in two of them. Multiple limited syncs created holes; patching them spliced timelines "all over the place", leaving the live timeline in a non-terminal position: "live timeline 0 is no longer live - it has a neighbouring timeline" froze Element (element-web#8593 S-Critical, #9241, #7507, #9229). The fix refused splices that would break liveness (matrix-js-sdk#873) rather than changing the model.
- Element Android (2022): UI updates matched database change-set indices to display indices, which diverged, giving missing, swapped or duplicated messages (element-android#5528).
- Hydrogen (2020): "Sync failed because of Error: Unknown Fragment id 10" (hydrogen-web#43).

Triggers. Back-pagination that reaches events already received by sync; empty sync batches with fresh `prev_batch`; repeated limited syncs; cache reloads.

Affected. element-web/matrix-js-sdk 2017 to 2019, hydrogen-web 2020, element-android 2022, matrix-rust-sdk and Element X 2025 to 2026.

Evidence:
- https://github.com/matrix-org/matrix-rust-sdk/pull/4748
- https://github.com/matrix-org/matrix-rust-sdk/issues/4746
- https://github.com/element-hq/element-x-ios/issues/3769
- https://github.com/element-hq/element-x-android/issues/4425
- https://github.com/matrix-org/matrix-rust-sdk/issues/5416
- https://github.com/matrix-org/matrix-rust-sdk/pull/6872
- https://github.com/element-hq/element-web/issues/8593
- https://github.com/matrix-org/matrix-js-sdk/pull/873
- https://github.com/element-hq/element-android/pull/5528

Classification: ARCHITECTURAL (persistence and ordering model).

Invariant. Within a room's event store, each event ID appears at most once, and each slot holds one event (enforced by database constraints and checked in tests). Merging a batch removes every overlapping event from its old slot and reinserts the batch in server order at the gap it fills, so relative order inside a batch from the server is always preserved. A gap's token is only discarded when the batch is proven to connect (sync report, mode 4).

Regression test (deterministic, proxy-scripted). Script the sequence: sync [D,E,F]; sync [] with `prev_batch` PB1; `/messages?from=PB1` returns [A..F]. Assert stored order A..F. Property test (no server): random interleavings of overlapping sync and pagination batches against a model; assert order and uniqueness after each step.

---

## 3. In-flight pagination or loads applied after the timeline changed underneath

Symptom. A chunk of old messages prepended in the wrong place after a reset; thread pages appended instead of prepended after switching rooms; a timeline stuck showing only the newest message after a reset races with a local echo; back-pagination that reaches the start of the room and then keeps going.

Root cause. Pagination, sync handling, timeline resets and local echo insertion ran concurrently on shared timeline state with no cancellation or generation check:

- "No cancellation of in-flight requests on timeline clear" let a back-pagination started before a clear prepend its stale result (matrix-rust-sdk#2638, fixing element-x-android#1076 and element-x-ios#1787).
- The event cache reset the paginator too late after a limited sync, so the timeline reported "start of room" from the old state (matrix-rust-sdk#3974).
- A sliding sync reset racing a local echo left the timeline showing only the latest message (matrix-rust-sdk#6709, 2026).
- Element Web thread pagination raced thread load and appended old pages (element-web#26555).
- `run_backwards_until` restarts mixed events from earlier rounds (matrix-rust-sdk#7177, open 2026) and back-paginations loop (matrix-rust-sdk#7168, 2026).
- Element X Android: a back-pagination loop at the encryption banner because two lists of items were used to compute pagination state (element-x-android#2041).

Triggers. Leaving and re-entering rooms quickly, limited syncs arriving during pagination, sending while a reset happens, thread view switching.

Affected. matrix-rust-sdk and Element X 2023 to 2026, element-web 2023.

Evidence:
- https://github.com/matrix-org/matrix-rust-sdk/pull/2638
- https://github.com/element-hq/element-x-android/issues/1076
- https://github.com/matrix-org/matrix-rust-sdk/pull/3974
- https://github.com/matrix-org/matrix-rust-sdk/issues/6709
- https://github.com/element-hq/element-web/issues/26555
- https://github.com/matrix-org/matrix-rust-sdk/issues/7168
- https://github.com/matrix-org/matrix-rust-sdk/pull/7177
- https://github.com/element-hq/element-x-android/pull/2041

Classification: ARCHITECTURAL (concurrency model).

Invariant. All mutations of one room's timeline (sync batch, pagination result, local echo change, reset) are serialized through a per-room actor. Every asynchronous operation captures the room's timeline generation (and the gap token it targets) when it starts, and its result is discarded if the generation changed or the gap no longer exists. Nothing outside the actor mutates timeline state.

Regression test (fault injection, delayed response). Proxy delays one `/messages` response by 5 s. During the delay, nio sends 30 messages to force a limited sync to Fabric and Fabric sends a local message. When the delayed response lands, assert it is applied to the gap it targeted (or discarded) and never prepended above newer events; local echo still visible; no duplicates.

---

## 4. Wrong termination of pagination: false "beginning of room", infinite pagination, repeated history

Symptom. "Scrollback incorrectly claims beginning of room"; "you can't see earlier messages" in a room you have read for months; endless spinner paginating a room without shared history; the same messages repeating forever while scrolling up.

Root cause. Clients used heuristics (empty chunk, missing `end`, end of local cache) for "no more history" that differ between servers:

- Synapse returns empty `chunk` with a new `end` token for long stretches of invisible history (for example `joined` history visibility) and can do so "for ages (like, hours)" (synapse#13128). A client that stops on an empty chunk declares the start of the room; one that does not stop spins (element-web#1204, 2016, "stuck paginating forever when you join a room without shared history").
- Conduit omits `end` when there is nothing more, as the spec says; Element Android relied on `end` always being present and looped, repeating the timeline and read receipts (element-android#5166, fix element-android#5168).
- Rust SDK emitted `TimelineStart` when the event cache was empty but the state store already knew the room (matrix-rust-sdk#4891); Element X claimed the beginning of the room in public rooms (element-x-ios#3768); Element Web reported "you can't see earlier messages" intermittently (element-web#21434).
- `/messages` failures (remote server gone, "Host not in room", synapse#12490, #3736) surfaced as terminal.

Triggers. History visibility boundaries, rooms mostly full of hidden or redacted events (synapse#18492), federation backfill failures, empty or cold caches, servers other than Synapse.

Affected. element-web 2016 and 2022, element-android 2022 (Conduit), matrix-rust-sdk and Element X 2025, synapse ongoing.

Evidence:
- https://github.com/element-hq/synapse/issues/13128
- https://github.com/element-hq/element-web/issues/1204
- https://github.com/element-hq/element-android/issues/5166
- https://github.com/element-hq/element-android/pull/5168
- https://github.com/matrix-org/matrix-rust-sdk/issues/4891
- https://github.com/element-hq/element-x-ios/issues/3768
- https://github.com/element-hq/element-web/issues/21434
- https://github.com/element-hq/synapse/issues/12490

Classification: ARCHITECTURAL (pagination contract).

Invariant. The start of the room is reached only when the server response omits `end` or when the `m.room.create` event is stored. An empty chunk with an `end` token means "continue", subject to a per-request budget, background continuation and a visible "loading older history" state; a `/messages` error is "retry later", never "start of room". A pagination response whose `end` equals its `start` (or equals a token already used) is treated as no progress and stops with an error state rather than looping.

Regression test. tuwunel room with `history_visibility: joined`, 500 events before Fabric's join: assert Fabric shows "history not visible" boundary, not a spinner forever and not "start of room" above the join. Proxy variant: `/messages` returns 20 empty chunks with advancing tokens then real events: assert Fabric eventually shows them. Proxy variant: strip `end` from a response that has events: assert no loop and correct termination.

---

## 5. Scroll position jumps when content above or below the anchor changes size

Symptom. While reading history, the timeline jumps as images load, reply previews resolve, read receipts move, the typing indicator appears, the composer grows to two lines, or a page of history is inserted. Users lose their place; "scroll jumping" bugs span 2015 to 2026.

Root cause. Scroll position was tracked as a pixel offset from the top or bottom of the content, and item heights changed after layout:

- Element Web: "Scrolling jumps" (element-web#2646, 2016, ScrollPanel only had "stickyBottom"), jumps while back-paginating (#6265, #6637, #3662), images popping in because no space was reserved (#6654, #6742 for encrypted images, regressed again #25082 in 2023), reply previews of variable height (#21585, Z-Chronic), typing indicator bounce (#19855), read receipts (#17562), bubble layout (#20302), backfill flicker (#20341). The 2019 rewrite set the timeline height manually in 200 px increments because "setting scrollTop while scrolling tends not to work well on Chrome on macOS" (element-web#8565); a new epic opened in 2025 (element-web#29971).
- Element X iOS: composer going multiline scrolls the table (element-x-ios#1244), thumbnails and reply previews loading caused an infinite scroll-jump loop (element-x-ios#3786).
- Element Android: returning from an image viewer always jumped to the bottom (element-android#8090, #7877, #8021).
- Hydrogen: scroll jumps when loading more (hydrogen-web#130).

Triggers. Media without dimensions, decrypting media, reply previews fetched later, late decryption changing a UTD placeholder into a long message, edits changing content height, font or window size changes, inserting older history.

Affected. element-web 2016 to 2025, Element X iOS 2023 to 2025, element-android 2023, hydrogen-web 2020.

Evidence:
- https://github.com/element-hq/element-web/issues/2646
- https://github.com/element-hq/element-web/issues/8565
- https://github.com/element-hq/element-web/issues/29971
- https://github.com/element-hq/element-web/issues/6654
- https://github.com/element-hq/element-web/issues/25082
- https://github.com/element-hq/element-web/issues/21585
- https://github.com/element-hq/element-x-ios/issues/1244
- https://github.com/element-hq/element-x-ios/issues/3786
- https://github.com/element-hq/element-android/issues/8090

Classification: ARCHITECTURAL (rendering pipeline).

Invariant. Scroll position is an anchor (event or gap ID plus an offset within that item), not a pixel offset. Any change to items above the anchor (insertion, height change) keeps the anchor at the same on-screen position. Every item has a stable estimated height before its content loads (media uses `info.w/h` or a fixed placeholder; reply previews and UTDs reserve a fixed height). Being at the live edge is a separate mode ("pinned to bottom") with explicit enter and exit rules.

Regression test (UI-level, deterministic). Render the timeline view model in an off-screen NSView test host with 300 events, anchor on E100. Insert 50 older events, grow E120's height by 200 pt (simulated image load), turn a UTD placeholder above the anchor into a 30-line message, toggle the typing indicator. After each change assert E100's frame origin is unchanged within 1 pt.

---

## 6. Pagination feedback loops and tight loops

Symptom. 100% CPU, frozen UI, the timeline paginating forward or backward forever, scroll position oscillating between two places.

Root cause. Pagination was triggered by scroll events or "viewport not full" checks that the pagination result itself re-triggered:

- Element Web: tight loop between a scroll event and a React update in a room with 1.5 screens of history (element-web#1089, 2016); infinite pagination caused by long messages (matrix-react-sdk#1045, 2017); bouncing between the read marker and the bottom (element-web#3787); forward-paginating infinitely after jumping to a hidden event (element-web#22123); "stuck in scroll loop" (element-web#23208, S-Critical, Z-Chronic); scrollback stuck in encrypted rooms (element-web#18325, Z-Chronic); `getEvents` infinite loop (element-web#23836).
- Hydrogen: endless backfill loop at 100% CPU (hydrogen-web#160).
- Element X iOS: room list reloading in a tight loop on scroll (element-x-ios#885).

Triggers. Rooms where most events are hidden (so a page adds no visible height), very tall messages, jumping to hidden events, encrypted rooms where events decrypt late.

Affected. element-web 2016 to 2022, hydrogen-web 2020, Element X iOS 2023.

Evidence:
- https://github.com/element-hq/element-web/issues/1089
- https://github.com/matrix-org/matrix-react-sdk/pull/1045
- https://github.com/element-hq/element-web/issues/22123
- https://github.com/element-hq/element-web/issues/23208
- https://github.com/element-hq/element-web/issues/18325
- https://github.com/element-hq/element-web/issues/23836
- https://github.com/element-hq/hydrogen-web/issues/160
- https://github.com/element-hq/element-x-ios/issues/885

Classification: ARCHITECTURAL (pagination trigger design).

Invariant. Pagination requests are driven by a single controller with explicit state per direction (idle, loading, exhausted, error) that issues at most one request per direction at a time, requires measurable progress (new items or a new token) between requests, and stops after a budget until the user scrolls again. Layout callbacks never issue requests directly.

Regression test. Room where the last 400 events are hidden membership events and 10 visible messages are older: open the room; assert Fabric shows the 10 messages within a bounded number of `/messages` calls and CPU returns to idle. Jump to a hidden event's permalink: assert no forward pagination loop (request count bounded).

---

## 7. Hidden and filtered events make scrollback slow or stuck

Symptom. In rooms flooded with joins and leaves, or with mass redactions, scrolling back takes many slow requests per screen and appears stuck.

Root cause. The client requested 20 events per page and filtered most of them out locally ("you just get stuck on the thousands of member events that we only paginate 20 at a time", element-meta#1339, 2022 to 2023, +19). Server behaviour compounds it: mass redactions make Synapse send limited syncs and break low-limit `/messages` (synapse#18492), Synapse returns unredacted blank events in redaction-heavy rooms (synapse#5950), and private history returns empty pages (synapse#13128).

Triggers. Spam waves, moderation bots redacting thousands of events, bridged rooms with presence-like noise, "show hidden events" off.

Affected. element-web 2022 to 2023, synapse ongoing.

Evidence:
- https://github.com/element-hq/element-meta/issues/1339
- https://github.com/element-hq/element-meta/issues/491
- https://github.com/element-hq/synapse/issues/18492
- https://github.com/element-hq/synapse/issues/5950
- https://github.com/element-hq/synapse/issues/13128

Classification: local (pagination policy), with an architectural hook: the visibility rules must be computable during pagination, not only at render time.

Invariant. Back-pagination continues until it has added a target number of visible items (or the budget is exhausted), uses server-side filters where possible (`lazy_load_members`, `not_types` for event types Fabric never displays), and collapses runs of hidden state into a single summary row.

Regression test. nio creates 2,000 join/leave events then 10 messages above them; Fabric opens the room from the bottom; assert the 10 messages appear after one user scroll gesture with fewer than N requests and no UI stall.

---

## 8. Jump to event, permalinks and read-marker jumps land in the wrong place or a blank timeline

Symptom. "Failed to load timeline position" and a blank timeline after clicking jump to unread (element-web#20927, +17), permalinks that work once, permalinks landing two to three pages off, jump to first unread going far back, jumps that take ten seconds, a room stuck unable to scroll to the bottom after a catch-up, and after jumping to unread, messages reordered with a thread reply shown in the main timeline.

Root cause. Focused views were built as separate, ad hoc timelines with their own loading logic, not as windows over the same event store:

- js-sdk/Element Web created a new timeline around the target via `/context` and then had to join it to the live timeline (see mode 2); failures left blank views (element-web#20927), or misplaced scroll (element-web#27507, #23845, #26179), jumped far back because the read marker was wrong (element-web#4588, #1146), were slow because `/context` was uncached (element-web#4727), and broke liveness after a catch-up (element-web#1389).
- After jump to unread, thread events leaked into the main timeline out of order (element-web#21922).
- Rust SDK: focused timelines bypassed the event cache entirely, neither reading nor writing it, and received updates "using indices" (matrix-rust-sdk#5954, December 2025).

Triggers. Old permalinks, search results, notification taps to old events, reply-quote clicks, read markers far back.

Affected. element-web 2016 to 2024, matrix-rust-sdk 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/20927
- https://github.com/element-hq/element-web/issues/27507
- https://github.com/element-hq/element-web/issues/26179
- https://github.com/element-hq/element-web/issues/4588
- https://github.com/element-hq/element-web/issues/4727
- https://github.com/element-hq/element-web/issues/1389
- https://github.com/element-hq/element-web/issues/21922
- https://github.com/matrix-org/matrix-rust-sdk/issues/5954

Classification: ARCHITECTURAL (timeline windows over a shared store).

Invariant. A focused view is a window over the same per-room event store and gap structure as the live view. Loading around an event writes the `/context` result into the store as a chunk bounded by gaps; when the chunk meets the live chunk (proven by overlap), they merge. The UI scrolls to the target by anchor (mode 5). A failure to load shows an inline error with retry, never a blank timeline.

Regression test. nio sends 1,000 messages; Fabric opens a permalink to message 100 (cold cache). Assert message 100 is centred, scrolling down eventually reaches the live end with no duplicates and no gap left, and opening the same permalink again from the live end is served from the store without `/context`.

---

## 9. Ordering by timestamp or arrival instead of a single server order

Symptom. A message pinned at the bottom of a conversation every time new messages arrive; state events shown in the wrong place; thread replies dropped because they "arrived out of order"; very old events appearing in the live timeline.

Root cause. Clients mixed three orders: `origin_server_ts` (sender-controlled, subject to clock skew and bridges), local arrival time, and the server's stream or topological order. js-sdk still uses timestamps in several places and documents it as wrong (matrix-js-sdk#3325: "The correct order to use is the order in which they are provided during the sync request"); Element Web dropped thread messages because of an inconsistent `localTimestamp` (element-web#26254, S-Critical). Old events fetched by Synapse via `get_missing_events` arrive through `/sync` and look new (element-meta#1491, open since 2016). Element Web showed an older message pushed to the bottom (element-web#9894); Element X misordered a state event until restart (element-x-ios#490, S-Critical); the Rust SDK switched client-side receipts to sync order (matrix-rust-sdk#2978) and clamps malicious future timestamps (matrix-rust-sdk#5648).

Triggers. Clock skew between servers or devices, bridges that set timestamps, federation catch-up, mixing events from `/sync`, `/messages` and `/relations`.

Affected. element-web/matrix-js-sdk 2016 to 2026, Element X 2023 to 2025.

Evidence:
- https://github.com/matrix-org/matrix-js-sdk/issues/3325
- https://github.com/element-hq/element-web/issues/26254
- https://github.com/element-hq/element-meta/issues/1491
- https://github.com/element-hq/element-web/issues/9894
- https://github.com/element-hq/element-x-ios/issues/490
- https://github.com/matrix-org/matrix-rust-sdk/pull/2978
- https://github.com/matrix-org/matrix-rust-sdk/pull/5648

Classification: ARCHITECTURAL (ordering source of truth).

Invariant. The timeline order is the server order: sync batches in stream order, pagination batches in the order returned, merged by the gap structure. `origin_server_ts` is display-only (clamped to now for "future" values) and never used to order, deduplicate, compute unread state or decide thread membership. Late-arriving old events are placed by topology when known (via pagination), and the product decides how to surface events that arrive live but are historic.

Regression test (proxy, clock skew). nio's server clock is not controllable on tuwunel, so inject via proxy: rewrite `origin_server_ts` of a live message to one year in the past and another to one year in the future. Assert both appear at the live end in arrival order, date separators use clamped values, and unread counts include both.

---

## 10. Duplicate timeline items and identity confusion

Symptom. The same message repeated, sometimes infinitely; duplicate date separators; diffable data source crashes from duplicate identifiers; read receipts repeating.

Root cause. Items were identified by position or by a key that is not unique across sources (local echo vs remote echo, sync vs pagination, thread vs main):

- Element X iOS: "If a timeline is opened before the message trickling is finished we get duplicate identifiers. This causes crashes on the diffable datasource" (element-x-ios#530, S-Critical); duplicate date separators from local echo (element-x-ios#2256) and for one frame on open (element-x-ios#2701).
- Element Android: messages and receipts repeating infinitely (element-android#5690), repeated timeline on Conduit (element-android#5166), index-based updates producing duplicates (element-android#5528).
- Element Web: duplicates after an update (element-web#21266), events shown multiple times (element-web#11933).
- Rust SDK: uniqueness of event IDs within a linked chunk was not enforced until 2026 (matrix-rust-sdk#6872).

Triggers. Opening a room during catch-up, local echo replaced by remote echo, pagination overlapping sync, servers that return different `end` semantics.

Affected. element-web 2020 to 2022, element-android 2022, Element X 2023 to 2026.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/530
- https://github.com/element-hq/element-x-ios/issues/2256
- https://github.com/element-hq/element-x-ios/issues/2701
- https://github.com/element-hq/element-android/issues/5690
- https://github.com/element-hq/element-web/issues/21266
- https://github.com/matrix-org/matrix-rust-sdk/pull/6872

Classification: ARCHITECTURAL (identity model).

Invariant. Every timeline item has a stable typed identity: `EventID` for remote events, `TransactionID` for local echoes (linked to an `EventID` once known, keeping the same item identity), and a synthetic ID for virtual items (date separators, gaps, read marker) derived deterministically from their neighbours. The view model is a function of the store; diffs to the UI are computed by identity, never by index arithmetic across layers.

Regression test. Property test over the view-model builder: random sequences of sync batches, overlapping pagination, local echo send and remote echo arrival (including remote echo arriving before the `/send` response). Assert no two items share an identity and every event appears once. Integration: send 20 messages from Fabric while nio sends 20, with the proxy reordering `/send` responses after sync.

---

## 11. Stale timeline shown as current

Symptom. After foregrounding or launching from a notification, the room shows old content with no spinner; the user replies to a conversation that has moved on; the new-messages button appears but tapping it does nothing.

Root cause. The view showed cached data as if live, with no representation of freshness: Element iOS showed a stale view with no spinner (element-ios#5127, S-Critical; element-ios#4471, X-Regression), and a gap after opening from a notification (element-ios#4788). Element X showed stale contents without any spinner (element-x-ios#3130) or stuck stale with bad connectivity (element-x-ios#3115). Element Web: element-web#19374 is still open.

Triggers. Resume from background, launch from notification, flaky network, sync stalled (sync report, mode 7).

Affected. element-ios 2021, Element X iOS 2024, element-web 2021 to present.

Evidence:
- https://github.com/element-hq/element-ios/issues/5127
- https://github.com/element-hq/element-ios/issues/4471
- https://github.com/element-hq/element-ios/issues/4788
- https://github.com/element-hq/element-x-ios/issues/3130
- https://github.com/element-hq/element-web/issues/19374

Classification: ARCHITECTURAL (view model carries freshness).

Invariant. Every timeline view model carries the position it is current to and whether the live edge is confirmed by a sync completed after the view opened. Until confirmed, the live edge shows a catching-up state. Notification taps open the room and immediately request a sync with that room prioritized.

Regression test. Fabric backgrounded (agent owns sync) while nio sends 30 messages; agent posts a notification; tap opens Fabric. Assert the view shows "catching up" until the batch containing the tapped event is committed and the tapped event is visible and anchored.

---

## 12. History around the join boundary missing

Symptom. "Missing events received before accepting room invite" (S-Critical, Frequent); history from before accepting an invite not shown although the sender shared keys; history only appears after another message triggers federation backfill; new messages in old threads invisible to new members.

Root cause. Mixed. Clients did not paginate back from the join event when the server's join-time sync was limited or partial (Element X 2023: element-x-ios#1240, #1170, #2024, often combined with keys not being applied); Synapse did not backfill on rejoin (synapse#15717) or only backfilled up to a hard-coded 100 events (synapse#19153); history arrived only after a later event triggered backfill (matrix-js-sdk#4374); thread messages whose roots predate a member's visibility were never surfaced (element-meta#2170).

Triggers. Accepting invites after a delay, federated rooms, rejoining after a long time, history visibility `invited` or `joined`.

Affected. Element X iOS 2023, element-web 2023, matrix-js-sdk 2024, synapse 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/1240
- https://github.com/element-hq/element-x-ios/issues/1170
- https://github.com/element-hq/element-x-ios/issues/2024
- https://github.com/element-hq/synapse/issues/15717
- https://github.com/element-hq/synapse/issues/19153
- https://github.com/matrix-org/matrix-js-sdk/issues/4374
- https://github.com/element-hq/element-meta/issues/2170

Classification: local (pagination after join plus crypto key application), relying on modes 1 and 4.

Invariant. When a room becomes joined, the store records a gap before the first received event; opening the room paginates into it until the history visibility boundary or the room start. Events that become decryptable later (keys arriving) are re-rendered in place.

Regression test. nio creates an encrypted room with `history_visibility: shared`, sends 30 messages, invites Fabric; Fabric accepts after nio sends 10 more. Assert Fabric shows all 40 (with keys shared by nio per MSC3061 or marked as undecryptable history), in order.

---

## 13. Memory growth and crashes from unbounded timelines

Symptom. Crash after scrolling back two weeks in an active room; 6.4 GB RAM and a white screen when scrolling a chat with voice messages; crashes on thread timelines after a gap.

Root cause. Timelines kept every loaded item and its rendering resources in memory, with no unloading: Element X iOS crashed after long scrollback (element-x-ios#2116, S-Critical); Element Desktop reached 6.4 GB (element-desktop#2765, S-Critical, 2026); js-sdk leaked room state objects across limited syncs (matrix-js-sdk#395); Element Android crashed on range validation in thread timelines after a gap (element-android#6461) and on `additionalTopSpace` (element-android#5535). The Rust SDK's token check (matrix-rust-sdk#2638) was explicitly a step towards "clearing parts of the timeline to constrain memory usage".

Triggers. Long scrollback sessions, media-heavy rooms, multiple open rooms, gaps in thread timelines.

Affected. matrix-js-sdk 2017, element-android 2022, Element X iOS 2023, element-desktop 2026.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/2116
- https://github.com/element-hq/element-desktop/issues/2765
- https://github.com/matrix-org/matrix-js-sdk/pull/395
- https://github.com/element-hq/element-android/issues/6461
- https://github.com/matrix-org/matrix-rust-sdk/pull/2638

Classification: ARCHITECTURAL (windowing over a persistent store).

Invariant. The in-memory timeline is a bounded window over the on-disk store: items far from the viewport are evicted (and re-read from SQLite on demand), media decoders and players are released when off-screen, and memory per open room is bounded independent of how far the user scrolled.

Regression test. Seed a room with 20,000 messages including 500 images; scroll from the live end to the start and back (automated). Assert resident memory stays under a fixed budget, no crash, and anchor positions are restored correctly when evicted items are reloaded.

---

## 14. Per-room timeline lifecycle stalls (switching rooms, background work)

Symptom. Timeline stuck with an infinite spinner after visiting rooms several times; a room taking 10 to 20 seconds to load while work from a previously opened room continues; a timeline that never updates because the room was not subscribed.

Root cause. Timeline objects were created per visit and their background tasks (pagination, re-decryption, subscriptions) were not cancelled or were queued behind each other: Element X Android stuck after repeated visits (element-x-android#854), re-decryption for a previous room's gallery pagination blocking the next room (element-x-android#5580, 2025), Element X iOS room not subscribed so the timeline was dead (element-x-ios#1242), timeline objects recreated on each access until cached (matrix-rust-sdk#2163).

Triggers. Fast room switching, media galleries, notification navigation, sliding sync subscription windows.

Affected. Element X Android and iOS 2023 to 2025, matrix-rust-sdk 2023.

Evidence:
- https://github.com/element-hq/element-x-android/issues/854
- https://github.com/element-hq/element-x-android/issues/5580
- https://github.com/element-hq/element-x-ios/issues/1242
- https://github.com/matrix-org/matrix-rust-sdk/pull/2163

Classification: ARCHITECTURAL (concurrency and work scheduling).

Invariant. Per-room work is owned by a per-room actor that outlives views; view open and close only change priorities. Background work for rooms not on screen is lower priority than work for the visible room and is cancellable. Opening a room never waits on work queued for another room.

Regression test. Open room A's media gallery and start paginating 2,000 events; switch to room B. Assert B's first screen renders within a fixed budget (for example 300 ms after data is local) and A's work is deprioritized or cancelled.
