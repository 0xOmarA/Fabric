# Relations: edits, replies, reactions, redactions, threads and polls: failure modes

Domain: relations-edits-replies-reactions-threads. Group: sync-timeline.

This report covers events that point at other events (`m.relates_to`: `m.replace`, `m.annotation`, `m.thread`, `m.reference`, `m.in_reply_to`), redactions that cascade through them, and the aggregated views built from them (edited content, reaction counts, thread timelines and lists, poll results). Unread counts driven by threads and reactions belong to the unread report; the sending report covers queuing of relations to pending events.

## Overview

The digest matched 2,201 complaint items.

By repo: element-web 868, element-android 289, element-ios 186, matrix-rust-sdk 182, element-x-ios 134, matrix-react-sdk 122, element-x-android 108, matrix-js-sdk 74, sliding-sync 54, element-meta 38, synapse 38, riot-android 33, element-call 22, matrix-ios-sdk 22, hydrogen-web 13, element-desktop 10, matrix-authentication-service 5, sygnal 2, matrix-rust-components-swift 1.

By year: 2015 5, 2016 17, 2017 30, 2018 39, 2019 236, 2020 148, 2021 253, 2022 486, 2023 429, 2024 201, 2025 151, 2026 206.

How it evolved:

- 2018 to 2019: replies (2018) and then edits and reactions (2019, the "aggregations" work, MSC1849) produced the first spike. Edits not showing after pagination, reactions double-counted, edits of local echoes, stale aggregations after gappy syncs. Clients counted reactions with "a hack ... based on relations we know" because server aggregation was incomplete (matrix-ios-sdk#667).
- 2021 to 2023: threads. Element Web's thread implementation produced the largest cluster in the corpus for this domain: thread messages invisible or dropped, threads misordered, events leaking between thread and main timelines, blank timelines when thread roots were undecryptable, request storms fetching thread roots. In 2023 the Element Web team declined to fix a thread race because they were "not confident in making changes around the threads model without the refactoring and test suite" (element-web#24466).
- 2023 to 2026: Element X re-encountered edits showing original content, edits flip-flopping, redacted content in replies and previews; the Rust SDK reworked aggregations (2024 to 2025) and added persistent threads storage (2025). In 2025 and 2026 js-sdk was still fixing edit-aggregation races in threads.

The common root cause: aggregation was computed in the UI layer over whatever events happened to be loaded, in arrival order, with special cases per relation type and per source (sync, pagination, `/relations`, bundled `unsigned.m.relations`), instead of a persistent relation index keyed by target event ID that is independent of arrival order.

Failure modes are ordered by severity times frequency.

---

## 1. Edits applied or not depending on load and arrival order

Symptom. A message marked "(edited)" but showing the original text; edits visible live but lost after restart and pagination; an edit visible on one device but not another; in threads, the original shown instead of the edit in about 10% of cases.

Root cause. The displayed content of an event was computed from the edits present in memory when the event was rendered, not from a persistent index:

- Edits arriving before their target (common with pagination, threads and gaps) were dropped or not linked: js-sdk stored the edit in a relations container but the `targetEvent` stayed null because the thread was not initialised, "causing the aggregation to fail silently" (matrix-js-sdk#4980, 2025; more in matrix-js-sdk#5440, 2026; element-web#30617).
- Paginated originals came without their edits; Element X showed old content after leaving and returning (element-x-ios#2884, matrix-rust-sdk#3492); Element Android fixed "message edition is not rendered in e2e rooms after pagination" (element-android#3893); all three 2019 clients had to add "paginate edits back in time" (element-web#9491, element-android#122, element-ios#2402).
- Bundled edits in `unsigned.m.relations` were trusted or distrusted inconsistently: js-sdk ignored local edits older than the server-aggregated one (matrix-js-sdk#986), which then left content stuck when that edit was redacted (element-web#10290, open since 2019); the Rust SDK had to prefer bundled edits over pending ones and noted that bundled relations stored in its cache can be outdated (matrix-rust-sdk#4066).
- Server semantics changed: Synapse 1.79 stopped replacing content of edited events (MSC3925), requiring clients to handle both representations (matrix-rust-sdk#1785).
- Element X: "Edits sometimes show original msg" (element-x-ios#2252), "Element not showing message edit" in Element Web overnight (element-web#24515, S-Critical).

Triggers. Edits to old messages, edits arriving in a different sync batch or via pagination, gaps between original and edit, encrypted rooms, threads, cache reload, server version differences.

Affected. element-web/matrix-js-sdk 2019 to 2026, element-android and element-ios 2019 to 2021, Element X and matrix-rust-sdk 2023 to 2025.

Evidence:
- https://github.com/matrix-org/matrix-js-sdk/pull/4980
- https://github.com/element-hq/element-x-ios/issues/2884
- https://github.com/matrix-org/matrix-rust-sdk/issues/3492
- https://github.com/element-hq/element-android/pull/3893
- https://github.com/matrix-org/matrix-js-sdk/pull/986
- https://github.com/element-hq/element-web/issues/10290
- https://github.com/matrix-org/matrix-rust-sdk/pull/4066
- https://github.com/matrix-org/matrix-rust-sdk/pull/1785
- https://github.com/element-hq/element-x-ios/issues/2252
- https://github.com/element-hq/element-web/issues/24515

Classification: ARCHITECTURAL (relation index in the data model).

Invariant. The store keeps a relation index: (target event ID, relation type, relating event ID, sender, server order, validity). It is updated on every insert from any source, whether or not the target is present, and on every redaction. The effective content of an event is a function of the original and the valid `m.replace` events in the index (latest by server order, same sender, same type, not redacted); bundled aggregations are inserted into the index as ordinary relation rows, never used as a separate override. Display recomputes on any index change.

Regression test. nio sends M (old) then 100 messages, then edits M twice. Fabric starts cold, receives only the last 20 via sync (edits included), restarts, paginates back to M. Assert M shows the second edit. Variant: deliver the edit via sync and M via pagination later (edit before target). Variant: nio redacts the latest edit; assert the first edit's content is shown.

---

## 2. Local echo of relations: flip-flops, lost edits, invalid events

Symptom. An edit made while the original is still sending reverts to the original, then flips back seconds later; an edit being typed is lost when the remote echo of the original arrives; edits not shown until the server echoes them; editing a local echo produces an invalid event.

Root cause. The pending relation and the confirmed target were tracked in different places, and remote echoes replaced items wholesale:

- Element Web: "if you are mid-editing a message and its remote echo arrives, your edit gets lost" (element-web#13016, Z-Chronic); editing a locally echoed message did not update the echo (element-web#10545, Z-Chronic); editing a local echo produced an invalid event that Element X choked on (element-web#26554); still asking in 2025 for the ability to edit local echoes (element-web#31376).
- Element X: edits not locally echoed, appearing only after sync (element-x-ios#1493); edits "slowly flip back and forth between edited and original state" because the original's remote echo overwrote the pending edit, then the edit's remote echo restored it (element-x-ios#3831, 2025); own edit not shown (element-x-android#3170).

Triggers. Editing within seconds of sending, slow encryption or network, remote echo arriving between local edit and its send.

Affected. element-web 2019 to 2025, Element X 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/13016
- https://github.com/element-hq/element-web/issues/10545
- https://github.com/element-hq/element-web/issues/26554
- https://github.com/element-hq/element-web/issues/31376
- https://github.com/element-hq/element-x-ios/issues/1493
- https://github.com/element-hq/element-x-ios/issues/3831
- https://github.com/element-hq/element-x-android/issues/3170

Classification: ARCHITECTURAL (relation index plus outgoing queue model).

Invariant. Pending relations live in the outgoing queue and are projected into the relation index as provisional rows keyed by transaction ID, ranked after every confirmed relation for display. A remote echo of the target updates the target row only; it never discards provisional relations. A remote echo of the relation replaces its provisional row in place. Composer edit state is held separately from the timeline item and survives any change to it.

Regression test. Proxy delays Fabric's `/send` by 3 s. Fabric sends M, edits M to M' 500 ms later, and reacts with a thumbs-up. Assert the displayed text is M' continuously from the edit onwards (sample every frame in the test host) and the reaction is shown continuously, through both remote echoes. Variant: start editing M (composer open) while M's remote echo arrives; assert the composer text is untouched.

---

## 3. Reactions double-counted, lost, or resurrected

Symptom. Reactions counted twice or three times (fixed by refresh); infinite reaction counts on thread roots; reactions lost on old events after a restart; removed reactions reappearing after reload and then impossible to remove; the same emoji shown as two separate reactions.

Root cause. Reaction aggregation was a counter updated by events as they arrived, not a set:

- Element Web: duplicate copies of the same reaction event in the `Relations` structure (element-web#11161, #11710, #12351); own reactions counted twice in threads because local and remote echoes were both counted (element-web#20640), and thread panel plus main timeline both counting (element-web#20848).
- Element Android counted a sent reaction twice because local echo detection checked the send state instead of the ID (element-android#264); reactions lost on old events (element-android#4280).
- Element iOS: double and triple counts in TestFlight builds (element-ios#3884).
- Key normalization: "👍" and "👍️" (with variation selector) aggregated as different keys by the server and shown as two reactions (element-web#23752; element-meta#1799).
- Server-side delay: Synapse answered 200 to a reaction removal but kept returning the reaction for about four hours, so reload resurrected it (element-web#28249, synapse#18987).
- Performance: Element X dropped to 10 fps scrolling a room where every message had a reaction (element-x-ios#1780, on Conduit).
- Missing reactions for some messages (element-web#25596).

Triggers. Local echo plus remote echo, events visible in two timelines (thread and main), cache reload, emoji input differences, server caches.

Affected. element-web 2019 to 2024, element-android 2019 to 2021, element-ios 2020, Element X 2023, synapse 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/11161
- https://github.com/element-hq/element-web/issues/20848
- https://github.com/element-hq/element-android/pull/264
- https://github.com/element-hq/element-android/issues/4280
- https://github.com/element-hq/element-web/issues/23752
- https://github.com/element-hq/element-web/issues/28249
- https://github.com/element-hq/synapse/issues/18987
- https://github.com/element-hq/element-x-ios/issues/1780
- https://github.com/element-hq/element-ios/issues/3884

Classification: ARCHITECTURAL (aggregation as a set in the relation index).

Invariant. A reaction is a row (target, key, sender, relating event ID or transaction ID). Counts are derived as the number of distinct senders per (target, normalized key) over non-redacted rows. Local and remote echoes of the same reaction collapse by transaction ID and event ID. A reaction appears in every view of its target (thread and main) from the same rows. Keys are normalized for display grouping (variation selectors) while the original key is kept for sending and redacting. Aggregation per event is O(number of reactions on it), computed in the store, not in the cell.

Regression test. nio and Fabric each react to M with "👍", nio also with "👍️"; Fabric removes its reaction while the proxy delays the redaction's remote echo; Fabric restarts. Assert the count shows nio only (one entry under the normalized key or two clearly distinct entries, per product decision), Fabric's removed reaction never reappears, and a thread-root reaction shows identically in the thread and main views. Performance: a room of 2,000 messages each with 5 reactions scrolls at 60 fps (signpost frame times).

---

## 4. Redactions not propagated through derived views

Symptom. A reply still quoting a deleted message; room list showing a deleted message or a removed image's filename; "deleted" messages visible in previews after an edit-then-delete; an edit's content still shown after the original is redacted; redacting `m.room.encryption` making the client think the room is unencrypted.

Root cause. Redaction updated the redacted event but not the places that had copied its content: reply previews (element-x-ios#1021, S-Critical), room list previews (element-x-ios#3068; element-web#17893, where the preview rendered the `m.replace` event, which itself was not redacted; fixed by matrix-react-sdk#12434 in 2024), edit aggregation keyed on a server-aggregated edit that was redacted (element-web#10290), the room state model (element-meta#1501: "If an m.room.encryption event is redacted, we think the room is no longer encrypted"), member display names after redacting a membership event (element-ios#443), a redactor's read receipt vanishing with the message (element-web#3511). On the server side, redaction-heavy rooms served unredacted blank events via `/messages` (synapse#5950).

Triggers. Moderation, users deleting messages shortly after sending, edit-then-delete sequences, redactions arriving in a later batch than the event.

Affected. element-web 2016 to 2024, element-ios 2016, Element X 2023 to 2024, synapse ongoing.

Evidence:
- https://github.com/element-hq/element-x-ios/issues/1021
- https://github.com/element-hq/element-x-ios/issues/3068
- https://github.com/element-hq/element-web/issues/17893
- https://github.com/matrix-org/matrix-react-sdk/pull/12434
- https://github.com/element-hq/element-web/issues/10290
- https://github.com/element-hq/element-meta/issues/1501
- https://github.com/element-hq/element-ios/issues/443
- https://github.com/element-hq/synapse/issues/5950

Classification: ARCHITECTURAL (redaction as a store-level cascade).

Invariant. Applying a redaction is one store transaction that: strips the event per the room version's redaction algorithm (persisting the redacted form), marks its relation rows invalid, invalidates every derived value that read it (effective content of its target if it was an edit, reply previews that quote it, room summary latest event, notification content), and leaves security-relevant state monotonic (a room that was encrypted stays encrypted). Reply previews are rendered from the store at display time, never copied into the reply.

Regression test. nio sends M, Fabric replies R quoting M, nio edits M to M', then redacts M. Assert R's preview shows "message deleted", the room preview no longer shows M or M', and search does not return M'. nio (as admin) redacts `m.room.encryption`; assert Fabric keeps encrypting.

---

## 5. Thread messages dropped, invisible or stale

Symptom. Messages sent to a thread visible in previews and other clients but missing from the thread (S-Critical, Frequent); new messages in old threads invisible; a thread reply missing when you reply at the same time; threads not fully loaded after reload; a thread disappearing entirely; a blank timeline when the thread root cannot be decrypted.

Root cause.

- js-sdk's `Thread.addEvent` dropped messages whose `localTimestamp` did not match the expected order, which happens when some messages arrive via sync and others via the relations API (element-web#26254, S-Critical; root-cause analysis in the issue and matrix-js-sdk#3325).
- Threads whose root was not loaded were not created, so new replies had nowhere to go (element-web#26494, S-Critical; element-meta#2170 for new members who cannot see the root).
- A race between the user's own thread reply and incoming replies lost one (element-web#24466, S-Critical); the team declined to fix it without a threads refactor.
- Reload left threads partially loaded with wrong counts (element-web#20709); a participated thread vanished (element-web#19607); thread view not showing the latest response (element-web#25035).
- An undecryptable thread root made the whole room timeline blank (element-web#24054, S-Critical).
- Element X: message in thread shown as UTD in main timeline with "Unsupported event" summary until the thread is opened (element-x-ios#4819, 2025); thread summaries not populating (element-x-ios#4789).

Triggers. Old threads, mixed sources (sync and `/relations`), concurrency between sending and receiving, encrypted roots, history visibility, reload.

Affected. element-web 2021 to 2023, element-meta 2023, Element X 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/26254
- https://github.com/matrix-org/matrix-js-sdk/issues/3325
- https://github.com/element-hq/element-web/issues/26494
- https://github.com/element-hq/element-meta/issues/2170
- https://github.com/element-hq/element-web/issues/24466
- https://github.com/element-hq/element-web/issues/20709
- https://github.com/element-hq/element-web/issues/24054
- https://github.com/element-hq/element-x-ios/issues/4819

Classification: ARCHITECTURAL (thread model).

Invariant. A thread is a derived view over the room store: all events with `m.thread` relation to root R, in server order, with gaps represented (see the timeline report). Thread existence does not depend on the root being loaded, decryptable or visible; a missing root renders as a placeholder that can be fetched. Thread events are inserted by the same per-room actor as everything else, so concurrent own and remote replies cannot race. An undecryptable or malformed event only affects its own row.

Regression test. nio creates root R and 30 replies over 3 days (simulated by sending then forcing gaps); Fabric joins late (`history_visibility: joined`, so R is invisible). nio sends a new reply. Assert Fabric shows a thread with a placeholder root containing the new reply. Concurrency: Fabric and nio reply to the same thread 20 times each with interleaving delays; assert all 40 replies appear once, in server order. Encrypted root with withheld key: assert the main timeline renders.

---

## 6. Events assigned to the wrong timeline (thread vs main)

Symptom. Thread replies shown in the main timeline after jumping to unread; main-timeline messages appearing as new threads in the thread list; a reaction to a thread message ending up on the main timeline; the thread disappearing and mangled messages appearing after reacting; your own thread replies shown as plain replies; quick replies to thread notifications going to the main timeline; notifications for thread messages opening the room instead of the thread.

Root cause. Whether an event belongs to a thread depends on its target's thread, which may be unknown. Clients guessed, and the guesses diverged per code path:

- js-sdk relied on callers to put events in the right timeline; mixing caused bugs, a guard was added and then reverted (matrix-js-sdk#2848, #2853).
- A reaction to an old thread event was placed in the main timeline because the thread of its target was not known (element-web#25450); js-sdk then fetched the parent via `/event` for every such relation until servers supported MSC4023 (`unsigned.m.thread_id`-style hint) (matrix-js-sdk#3427, element-web#25494), which caused the request floods in mode 8.
- element-web#21922 (jump to unread put a thread event in main), element-web#20707 (main timeline messages listed as threads), element-web#19459 (reaction to a thread message broke the thread).
- Element X: own thread replies not shown as threaded (element-x-ios#1883); threaded messages not falling back to replies for display (element-x-ios#477).
- Element Android: quick reply to a thread notification posted without the thread relation (element-android#7475); thread notification opens the room (element-android#7770).

Triggers. Relations to events whose thread is unknown (reactions, edits, redactions of thread events), jumping into the past, reload, notification actions.

Affected. element-web/matrix-js-sdk 2021 to 2023, element-android 2022, Element X iOS 2023.

Evidence:
- https://github.com/matrix-org/matrix-js-sdk/pull/2848
- https://github.com/matrix-org/matrix-js-sdk/pull/2853
- https://github.com/element-hq/element-web/issues/25450
- https://github.com/matrix-org/matrix-js-sdk/pull/3427
- https://github.com/element-hq/element-web/issues/21922
- https://github.com/element-hq/element-web/issues/20707
- https://github.com/element-hq/element-x-ios/issues/1883
- https://github.com/element-hq/element-android/issues/7475

Classification: ARCHITECTURAL (thread membership as a derived, persistent attribute).

Invariant. Each stored event has a `threadRoot: EventID?` attribute computed once, from its own `m.thread` relation, or for relations (reactions, edits, redactions) from the target's `threadRoot` when known, or from a server hint (`unsigned` thread ID) when present; when unknown it is marked unresolved and resolved later when the target arrives, in the same transaction that inserts the target. Thread and main views filter on this attribute only. Outgoing replies inside a thread always carry `m.thread` plus `is_falling_back` and `m.in_reply_to` per spec; notification actions carry the thread root.

Regression test. nio creates a thread under R with reply T; 30 main messages follow; Fabric cold-starts with only the last 20 events; nio reacts to T and edits T. Assert Fabric shows neither in the main timeline, and when the thread is opened, T shows the edit and the reaction. Quick reply from a Fabric agent notification on a thread message lands in the thread (nio checks `m.relates_to`).

---

## 7. Thread lists and thread timelines misordered

Symptom. Threads listed in random order; paginated thread-list chunks sorted individually; thread timelines with pages appended instead of prepended; messages in threads always in reverse order on conduwuit.

Root cause. Order was derived from per-page sorting or timestamps rather than a single ordering key, and server differences were not normalized: element-web#25522 (X-Regression), #23876, #21439 ("the paginated chunks are sorted individually"), #26555 (thread pagination race appends older pages), element-web#27664 (conduwuit returns `/relations` in a different order and Element displayed it reversed). The Rust SDK's thread event cache inserted a gap on every non-limited sync, making the persistent thread cache nearly useless (matrix-rust-sdk#7036, 2026).

Triggers. Many threads, paginated thread lists, servers other than Synapse, room switches mid-pagination.

Affected. element-web 2022 to 2024, matrix-rust-sdk 2026.

Evidence:
- https://github.com/element-hq/element-web/issues/25522
- https://github.com/element-hq/element-web/issues/23876
- https://github.com/element-hq/element-web/issues/21439
- https://github.com/element-hq/element-web/issues/26555
- https://github.com/element-hq/element-web/issues/27664
- https://github.com/matrix-org/matrix-rust-sdk/issues/7036

Classification: local, given modes 5 and 6 and the timeline report's ordering invariants.

Invariant. Thread list order is "latest thread activity by server order" computed in the store; thread timelines follow the room's server order; the `dir` parameter and response order of `/relations` and `/threads` are normalized per spec (`dir=b` newest first) regardless of server, verified by tests.

Regression test. On tuwunel: nio creates 30 threads, replies to them in a shuffled order. Assert Fabric's thread list order equals the reply order (latest first). Paginate a 200-message thread back and forth; assert strict order.

---

## 8. Request storms fetching related events

Symptom. Tens of thousands of `GET /relations` and `GET /event` requests after restart, the same event requested hundreds of times, CPU fans spinning; over a hundred `/event` requests blocking Element Web's startup for 20 seconds in 2025.

Root cause. Code paths that needed a related event (thread root, reply target, parent of a relation) fetched it from the server on demand with no request coalescing, no cache and no persistence: element-web#25395 ("a show-stopping DoS which happens every time you reload the app"); js-sdk redundant fetches of thread roots with listener leaks (matrix-js-sdk#3463); a promise-cache fix attempt was dropped (matrix-js-sdk#3530); element-web#30348 (2025) still blocking startup on `/event`. Jumping to permalinks took about 10 s because context was fetched again each time (element-web#4727).

Triggers. Reload with many threads, rooms with many replies to old messages, missing server support for MSC4023 or bundled data.

Affected. element-web/matrix-js-sdk 2017, 2023 to 2025.

Evidence:
- https://github.com/element-hq/element-web/issues/25395
- https://github.com/matrix-org/matrix-js-sdk/issues/3463
- https://github.com/matrix-org/matrix-js-sdk/pull/3530
- https://github.com/element-hq/element-web/issues/30348
- https://github.com/element-hq/element-web/issues/4727

Classification: ARCHITECTURAL (fetch layer).

Invariant. All by-ID event fetches go through one store-backed loader: it serves from SQLite first, coalesces concurrent requests for the same ID into one, persists results (including "not found" or "forbidden" with a retry-after), and limits concurrency per room and globally. Nothing on the startup path awaits a related-event fetch; missing related events render as placeholders.

Regression test. Seed a room with 200 replies to 50 distinct old messages and 50 threads; cold-start Fabric. Assert the room list renders before any `/event` call completes, and the number of `/event` plus `/relations` requests is at most the number of distinct missing IDs (each fetched once). Restart again: assert zero such requests.

---

## 9. Reply rendering depends on optional fields and fallbacks

Symptom. Replies shown blank or showing only the quoted message; image replies not showing the image; replying to an undecryptable message does nothing; reply-to-reply shows a double quote; clicking the quote jumps to the wrong message; reply previews missing until a gap is filled.

Root cause. Clients parsed the reply fallback (the quoted text embedded in `body`/`formatted_body`) or assumed `formatted_body` existed: Element Android assumed `formatted_body` is always present, so bridged replies (mautrix-discord) rendered blank (element-android#8162, +15; fixed by element-android#8947 in 2024 ahead of MSC2781 removing fallbacks; still element-android#8980, +14, 2025; image replies element-android#8432). Element Web nested fallbacks (element-web#7159, Z-Chronic). Element X: reply to a UTD did nothing (element-x-ios#1185, S-Critical). Hydrogen: reply targets not found until the gap was filled (hydrogen-web#650). Element Web: quote click jumps to the wrong message (element-web#19934). Reply previews of edited messages not collapsed (element-web#33480, 2026).

Triggers. Bridges and other clients with different formatting, MSC2781 fallback removal, encrypted targets, targets outside the loaded window.

Affected. element-web 2018 to 2026, element-android 2023 to 2025, Element X iOS 2023, hydrogen-web 2022.

Evidence:
- https://github.com/element-hq/element-android/issues/8162
- https://github.com/element-hq/element-android/pull/8947
- https://github.com/element-hq/element-android/issues/8980
- https://github.com/element-hq/element-web/issues/7159
- https://github.com/element-hq/element-x-ios/issues/1185
- https://github.com/element-hq/hydrogen-web/issues/650
- https://github.com/element-hq/element-web/issues/19934

Classification: local (rendering rule), relying on mode 8's loader.

Invariant. A reply is rendered from `m.relates_to.m.in_reply_to.event_id` plus the target looked up through the store-backed loader (placeholder while loading, "unable to decrypt" or "deleted" states rendered explicitly). Fallback text in received bodies is stripped (`mx-reply` in HTML, leading `> ` lines in plain text per spec) and never used as the source of the quote. Outgoing replies do not include fallbacks (per current spec) and work when the target is a UTD.

Regression test. nio sends replies with: no `formatted_body`, only `formatted_body` with `mx-reply`, a reply to an image, a reply to an event Fabric cannot decrypt, and a reply to an event 500 messages back. Assert each renders the reply text and a correct quote or placeholder, and clicking the quote anchors on the right event. Fabric replies to a UTD; nio receives a valid reply.

---

## 10. Encrypted relations and nested events not decrypted or mis-attributed

Symptom. Edits in encrypted rooms not applied after pagination; "Mismatched room_id for inbound group session" UTDs in threads; key requests never sent for thread messages; a thread message shown as UTD in the main timeline until the thread is opened.

Root cause. Decryption and repair paths only covered top-level timeline events:

- Bundled `unsigned.m.relations` contains a second encrypted event (the latest edit or thread reply). The Rust SDK decrypted only the main event, so the bundled edit was lost (matrix-rust-sdk#2976); Element Android had to handle decryption errors during incremental edit aggregation (element-android#388).
- Synapse strips `room_id` from events in sync responses, including events nested under `m.relations`; js-sdk re-added `room_id` only at the top level, so decrypting a nested thread event failed with "Mismatched room_id" (element-web#22094, analysis in the issue).
- Key requests were not issued for thread events (element-web#24723); Element X shows thread events as UTD in the main timeline until the thread is loaded (element-x-ios#4819).

Triggers. Encrypted rooms with edits and threads, late key arrival, events delivered nested rather than top-level.

Affected. element-web 2022 to 2023, element-android 2019 to 2021, matrix-rust-sdk 2023, Element X 2025.

Evidence:
- https://github.com/matrix-org/matrix-rust-sdk/issues/2976
- https://github.com/element-hq/element-android/issues/388
- https://github.com/element-hq/element-web/issues/22094
- https://github.com/element-hq/element-web/issues/24723
- https://github.com/element-hq/element-x-ios/issues/4819

Classification: ARCHITECTURAL (decode and decrypt pipeline).

Invariant. Decoding assigns `room_id` from the container to every event it encounters, including nested ones (bundled relations, `state_after`, thread summaries). Every encrypted event, wherever it was found, enters the same decrypt path and the same "retry when keys arrive" index, and its decrypted form is written back into the relation index. Key requests or backup lookups do not depend on which view the event appears in.

Regression test. nio (encrypted room) sends M, edits it, and replies in a thread; Fabric receives the edit and thread reply only as bundled relations on paginated events (proxy removes them from the live stream). Assert Fabric decrypts and applies both. Variant: withhold the key and deliver it later via to-device; assert both re-render.

---

## 11. Special aggregations (polls, location beacons) implemented separately

Symptom. Poll results breaking the chronological order of the store; edited polls showing old questions and options (needs two refreshes); crashes refreshing polls; each poll vote incrementing the unread counter; repeated identical vote events.

Root cause. Polls had their own aggregation and fetch logic outside the general relation model: matrix-ios-sdk refreshed a poll on `pollEnd` by fetching all related events and saving them into the store, breaking its chronological order (matrix-ios-sdk#1776); Element iOS crashed in `MXAggregatedPollsUpdater.refreshPoll` (element-ios#7421, S-Critical); edited polls not rendered (element-android#7938; element-web#26516, X-Regression, open; fix in 2026 element-web#34592); poll votes counted as unread messages (element-web#21115); duplicate vote events on repeated clicks (element-web#20129); polls in threads mis-reflected (element-web#20282); Element X Android crash on a poll with a Simplified Chinese locale (element-x-android#7596, 2026).

Triggers. Poll edits, poll ends fetched out of band, threads, locales.

Affected. matrix-ios-sdk and element-ios 2023, element-android 2023, element-web 2021 to 2026, Element X Android 2026.

Evidence:
- https://github.com/matrix-org/matrix-ios-sdk/pull/1776
- https://github.com/element-hq/element-ios/issues/7421
- https://github.com/element-hq/element-android/issues/7938
- https://github.com/element-hq/element-web/issues/26516
- https://github.com/element-hq/element-web/issues/21115
- https://github.com/element-hq/element-web/issues/20129
- https://github.com/element-hq/element-x-android/issues/7596

Classification: local, if mode 1's relation index is generic enough to host them.

Invariant. Every aggregation (edits, reactions, poll responses and ends, beacons) is a typed fold over relation-index rows for a target, computed in the store with the same insertion and redaction handling. Fetching related events never writes them into a timeline position; they go into the index and, if they belong in a timeline, through the normal merge. Notification and unread rules classify relation types explicitly.

Regression test. nio creates a poll, Fabric and two nio users vote (including changing votes and voting twice for the same option), nio edits the poll, then ends it; Fabric paginates from cold. Assert final tallies and edited question are correct, the vote events did not increase unread counts, and no duplicate vote was sent by Fabric for repeated clicks.

---

## 12. Server-side aggregation treated as authoritative when it is a hint

Symptom. Stale reaction counts and edit markers after a gappy sync; reaction removals resurrected; "(edited)" missing for paginated events; Synapse behaviour change silently changing displayed content.

Root cause. Bundled aggregations (`unsigned.m.relations`) are a snapshot at serialization time, can be cached, and their semantics changed over time (content replacement removed by MSC3925). Clients either ignored them (missing edits and counts on paginated events, element-web#9834, element-web#9743) or overrode local knowledge with them (matrix-js-sdk#986 leading to element-web#10290). The aggregation MSC acknowledged stale aggregations after gappy syncs (element-ios#2573, element-web#10330). Synapse kept serving a removed reaction for hours (synapse#18987); server-bundled annotations split variation-selector keys (element-web#23752).

Triggers. Gappy syncs, pagination, cached server responses, server upgrades.

Affected. element-web and element-ios 2019 to present, synapse 2023 and 2025, matrix-rust-sdk 2023 to 2024.

Evidence:
- https://github.com/element-hq/element-web/issues/9834
- https://github.com/element-hq/element-web/issues/9743
- https://github.com/element-hq/element-ios/issues/2573
- https://github.com/element-hq/element-web/issues/10330
- https://github.com/element-hq/synapse/issues/18987
- https://github.com/matrix-org/matrix-rust-sdk/pull/1785

Classification: ARCHITECTURAL (same relation index decision as mode 1).

Invariant. Bundled aggregations are ingested as hints: bundled relating events are inserted into the index as rows; bundled counts are used only for targets with no locally known relations of that type and are marked approximate; a local redaction or removal always wins over a later bundled snapshot that still contains the removed relation, unless the server returns the relating event again with a newer stream position.

Regression test. Proxy rewrites a paginated event's bundled reaction count to include a reaction Fabric has seen redacted. Assert Fabric does not resurrect it. Proxy removes all bundled data from `/messages`; assert edits and reactions still display once their relating events are fetched.
