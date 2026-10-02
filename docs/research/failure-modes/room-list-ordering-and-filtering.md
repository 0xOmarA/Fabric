# Failure modes: room list ordering, previews and filtering

Research for Fabric (native macOS Matrix client). Every link was validated
against the harvested corpus of 21 Element/Matrix repos.

## Overview

The digest matched 3219 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1416 | element-android | 198 |
| element-x-ios | 363 | matrix-rust-sdk | 185 |
| element-x-android | 305 | riot-android | 48 |
| matrix-react-sdk | 291 | synapse | 47 |
| element-ios | 224 | others | 142 |

By year: 2015=7, 2016=93, 2017=128, 2018=112, 2019=267, 2020=588, 2021=353,
2022=324, 2023=441, 2024=330, 2025=295, 2026=281.

Spikes match rewrites:

- **2020:** the "new room list" algorithm rewrite in Element Web, with a 588-item
  peak: duplicates, sticky-room jumps, and filtering lag.
- **2023:** Element X's sliding-sync room list: stale previews, holes, reload loops.
- **2024:** Element X switched to local sorting ([element-x-ios#3007](https://github.com/element-hq/element-x-ios/issues/3007),
  [element-x-ios#3035](https://github.com/element-hq/element-x-ios/issues/3035)).
- **2025-2026:** rust-sdk's "Latest Event API" redesign ([matrix-rust-sdk#4112](https://github.com/matrix-org/matrix-rust-sdk/issues/4112))
  and Element Web's third room list ([element-web#29239](https://github.com/element-hq/element-web/pull/29239)), whose performance
  PRs were still landing in Sep 2026 ([element-web#35043](https://github.com/element-hq/element-web/pull/35043)).

Each rewrite fixed the previous symptoms and reintroduced the same classes of bug.
The recurring causes:

1. The list is a cache derived through ad-hoc event listeners or positional
   diffs, not a projection of a persisted per-room summary.
2. "Latest event" and "activity timestamp" were computed in several places with
   different rules.
3. The list depended on the network (sliding-sync windows) for completeness.
4. One bad room could break the whole list.

---

## R1. List maintained by incremental event listeners misses triggers: "needs an extra message" to reorder, highlight or rename

- **Severity:** critical, frequent. **ARCHITECTURAL** (reactive data flow).
- **Symptom:**
  - In encrypted rooms a new message updated the preview but neither reordered
    nor highlighted the room until a second message arrived, even with mentions
    ([element-web#20859](https://github.com/element-hq/element-web/issues/20859), S-Critical, 2022, and again in
    [element-web#21416](https://github.com/element-hq/element-web/issues/21416)).
  - "Importance ordering broken" ([element-web#23554](https://github.com/element-hq/element-web/issues/23554)).
  - Room names not re-rendered after `m.room.name` changes ([element-web#17480](https://github.com/element-hq/element-web/issues/17480)).
  - An invite pushed and notified but not shown in the list ([element-web#6144](https://github.com/element-hq/element-web/issues/6144);
    also [element-web#5](https://github.com/element-hq/element-web/issues/5) in 2015).
  - Context menus and invites not refreshing ([element-web#17328](https://github.com/element-hq/element-web/issues/17328)).
  - Sort order not refreshing on new messages ([element-ios#5462](https://github.com/element-hq/element-ios/issues/5462),
    [element-ios#5105](https://github.com/element-hq/element-ios/issues/5105): "i keep missing invites and rooms with unread msgs").
  - The list not updating on send ([element-x-ios#1847](https://github.com/element-hq/element-x-ios/issues/1847)).
  - Previews not updating when Megolm keys arrive ([element-x-ios#1267](https://github.com/element-hq/element-x-ios/issues/1267)).
- **Root cause:**
  - The room-list store recomputed only on specific events.
  - Asynchronous decryption completion (`Event.decrypted`), redactions and
    receipts were separate signals that some code paths forgot to subscribe to.
    The fix for [element-web#20859](https://github.com/element-hq/element-web/issues/20859) was to listen for the decryption event
    ([matrix-react-sdk#7813](https://github.com/matrix-org/matrix-react-sdk/pull/7813)).
  - [element-web#23554](https://github.com/element-hq/element-web/issues/23554) was caused by a refactor that removed
    timeline and redaction listeners ([matrix-react-sdk#9494](https://github.com/matrix-org/matrix-react-sdk/pull/9494) reinstated them).
  - Every new event type (threads, beacons, polls) needed new subscriptions.
- **Triggers:** encryption (decrypt after receipt), key arrival from backup or
  forwarding, threads, redactions, state-only changes, and refactors that touch
  listener wiring.
- **Affected:** element-web 2015-2023, element-ios 2021-2022, Element X 2023-2024.
- **Fix history:** whack-a-mole: each regression was fixed by re-adding a listener.
- **Invariant:**
  - Every room has a persisted `RoomSummary` row (name, avatar, latest event,
    activity key, unread and highlight counts, tags, DM flag, membership, flags)
    updated in the same database transaction as the sync, decryption, redaction or
    receipt that changed its inputs.
  - The room list is a query over `RoomSummary` with change notifications driven
    by the store, not by event types.
  - Adding an event type cannot forget to update the list.
- **Regression test:**
  1. tuwunel: nio sends one message with a mention of Fabric's user into an
     encrypted room whose Megolm key reaches Fabric after the message (send the
     message first, then share the key via a delayed to-device).
  2. Assert that Fabric's list moves the room to the top and shows a highlight
     within one sync of key arrival, with no further messages.
  3. Repeat for a room rename, a redaction of the latest message, and an invite.

## R2. "Latest event" preview computed inconsistently: redacted, stale, missing local echo, outdated after restart

- **Severity:** major, frequent. **ARCHITECTURAL** (single source of truth for the
  latest event).
- **Symptom:**
  - Previews show redacted messages ([element-x-ios#1441](https://github.com/element-hq/element-x-ios/issues/1441),
    [element-x-ios#3068](https://github.com/element-hq/element-x-ios/issues/3068), [element-web#17893](https://github.com/element-hq/element-web/issues/17893)).
  - Previews lag reality by seconds to minutes ([element-x-ios#1173](https://github.com/element-hq/element-x-ios/issues/1173): "30-90 s",
    S-Critical).
  - Our own sent messages don't appear ([element-x-ios#1192](https://github.com/element-hq/element-x-ios/issues/1192),
    [element-x-ios#1294](https://github.com/element-hq/element-x-ios/issues/1294), [matrix-rust-sdk#2303](https://github.com/matrix-org/matrix-rust-sdk/issues/2303)).
  - Previews show "some random old cached event" ([element-x-ios#3007](https://github.com/element-hq/element-x-ios/issues/3007)).
  - Previews are outdated after launch while the position is correct
    ([element-x-android#5537](https://github.com/element-hq/element-x-android/issues/5537), [element-x-ios#4658](https://github.com/element-hq/element-x-ios/issues/4658)).
  - Previews are blank beyond page 4 ([element-x-ios#4828](https://github.com/element-hq/element-x-ios/issues/4828)).
  - The last message in the list is cleared or goes missing
    ([element-x-ios#4834](https://github.com/element-hq/element-x-ios/pull/4834)).
  - On web startup, over 100 `/rooms/{id}/event/{id}` requests block startup to
    render previews ([element-web#30348](https://github.com/element-hq/element-web/issues/30348)).
- **Root cause:**
  - **Stored in the wrong place.** The latest event was stored in `RoomInfo`,
    computed "in an ad-hoc way" from sliding-sync responses, and not from the
    event cache or send queue ([matrix-rust-sdk#4112](https://github.com/matrix-org/matrix-rust-sdk/issues/4112)).
  - **No single rule set.** Each consumer reimplemented the rules: is a state event
    a candidate, edits, redactions, threads, local echoes, UTDs.
  - **Slow lookups.** Computing it required a member lookup per room, which made
    the room list slow ([matrix-rust-sdk#2535](https://github.com/matrix-org/matrix-rust-sdk/issues/2535)).
  - **The redesign itself had races and gaps.** The redesign ([matrix-rust-sdk#5340](https://github.com/matrix-org/matrix-rust-sdk/pull/5340),
    [matrix-rust-sdk#5482](https://github.com/matrix-org/matrix-rust-sdk/pull/5482), [matrix-rust-sdk#5556](https://github.com/matrix-org/matrix-rust-sdk/pull/5556), [matrix-rust-sdk#5587](https://github.com/matrix-org/matrix-rust-sdk/pull/5587))
    shipped further fixes:
    - a send-queue vs remote-echo race left the value stuck at "LocalHasBeenSent"
      ([matrix-rust-sdk#6220](https://github.com/matrix-org/matrix-rust-sdk/pull/6220))
    - latest events needed re-decryption after keys arrived
      ([matrix-rust-sdk#5971](https://github.com/matrix-org/matrix-rust-sdk/pull/5971))
    - redaction handling ([matrix-rust-sdk#5932](https://github.com/matrix-org/matrix-rust-sdk/pull/5932))
    - missing updates ([matrix-rust-sdk#5938](https://github.com/matrix-org/matrix-rust-sdk/pull/5938))
- **Triggers:** redactions, edits, encrypted events decrypted late, local echoes,
  app restarts with partial caches, sliding-sync windows, and threads.
- **Affected:** element-web 2021-2025, Element X 2023-2026, rust-sdk 2023-2026.
- **Fix history:** a full redesign in rust-sdk 2024-2026, after three years of
  patches.
- **Invariant:**
  - `latestEvent(room)` is one function, recomputed in the same transaction when
    any event at or after the current candidate is inserted, decrypted, edited or
    redacted, or when the send queue changes.
  - Rules are explicit and table-tested:
    - main timeline only
    - message-like types plus invites
    - an edit replaces its target only if the target is current
    - redaction falls back to the previous candidate
    - local unsent beats remote only if newer
    - a UTD is shown as a UTD and recomputed on decrypt
  - It is persisted in `RoomSummary`, so startup never needs the network to
    render previews.
- **Regression test:** with tuwunel and nio, in sequence:
  1. Send A, send B, then redact B: the preview shows A.
  2. Edit A: the preview shows the edited A.
  3. Fabric sends C while offline (proxy blocks): the preview shows C as pending.
     Reconnect: the preview shows C as sent.
  4. Restart Fabric offline: the preview equals the last state with zero network
     calls.
  5. An encrypted message whose key arrives later: the preview changes from UTD
     to text.

## R3. Sort keys mixed from multiple sources and non-total comparators: wrong order, resurfacing ancient rooms, panics

- **Severity:** major, frequent. **ARCHITECTURAL** (one activity key per room).
- **Symptom:**
  - "Ancient inactive rooms resurfacing as unread" at the top
    ([element-web#19741](https://github.com/element-hq/element-web/issues/19741), 2021-2025).
  - Old spam invites rising to the top ([element-x-ios#3198](https://github.com/element-hq/element-x-ios/issues/3198)), and new invites
    sorted below existing rooms ([element-x-ios#4916](https://github.com/element-hq/element-x-ios/issues/4916), open 2026).
  - Invites all at the bottom ([element-x-ios#3047](https://github.com/element-hq/element-x-ios/issues/3047), [element-web#24546](https://github.com/element-hq/element-web/issues/24546)).
  - Ordering broken when switching spaces ([element-web#24527](https://github.com/element-hq/element-web/issues/24527), an inverted
    condition fixed by [matrix-react-sdk#10178](https://github.com/matrix-org/matrix-react-sdk/pull/10178)).
  - People and rooms not ordered by activity ([element-web#6132](https://github.com/element-hq/element-web/issues/6132), 2018).
  - The room list wouldn't populate because the sort hit `undefined.getTs()`
    ([element-web#23635](https://github.com/element-hq/element-web/issues/23635)).
  - rust-sdk panicked: "user-provided comparison function does not correctly
    implement a total order" ([matrix-rust-sdk#5783](https://github.com/matrix-org/matrix-rust-sdk/issues/5783)).
- **Root cause:**
  - **Two sort keys.** The `recency` sorter used either the room's server
    recency stamp (`bump_stamp`) or the latest event's timestamp, depending on
    availability. "This cannot work with a sort algorithm as the position of a
    particular room can be different based on what it is compared to"
    ([matrix-rust-sdk#5695](https://github.com/matrix-org/matrix-rust-sdk/pull/5695), [matrix-rust-sdk#5680](https://github.com/matrix-org/matrix-rust-sdk/pull/5680),
    [matrix-rust-sdk#5698](https://github.com/matrix-org/matrix-rust-sdk/pull/5698)).
  - **Non-transitive comparator.** The space-children comparator was not
    transitive ([matrix-rust-sdk#6434](https://github.com/matrix-org/matrix-rust-sdk/pull/6434)).
  - **Activity key derived from the wrong event.** Invites were ordered by the
    activity of the underlying room rather than the invite timestamp. Element Web
    took timestamps from whatever event the "recent" algorithm found (threads
    broke it in [element-web#23635](https://github.com/element-hq/element-web/issues/23635)).
  - **Unusual server values.** Negative `bump_stamp` values from the server needed
    a Ruma change ([matrix-rust-sdk#4026](https://github.com/matrix-org/matrix-rust-sdk/pull/4026)).
- **Triggers:** rooms without a computed latest event (not yet in the window),
  invites, state-only activity, thread activity, server bump rules differing from
  client rules, and clock-skewed `origin_server_ts`.
- **Invariant:**
  - Each room has a single persisted `activityKey`:
    - the stream position of the last "bump" event (message-like types per MSC4186
      bump list) or our own membership change, with the server's `bump_stamp` used
      only as a monotonic position, never mixed with timestamps
    - for invites, the invite event position or timestamp
  - The comparator orders by (section, activityKey desc, roomId) and is
    property-tested for totality, antisymmetry and transitivity on random inputs.
  - Swift `sort` must never receive a non-strict-weak ordering.
- **Regression test:**
  1. tuwunel: rooms R1-R5 with messages at known times, an invite I1 received
     last, a state-only change in R1 (topic), and a reaction in R2.
  2. Assert the order: I1 on top (invites section or first), then the
     message-activity order unaffected by the topic change and the reaction
     (according to Fabric's documented bump list).
  3. Property test with 10,000 random summaries: the comparator is a strict weak
     ordering.

## R4. Duplicated rows, holes, and tapping the wrong room from positional diffs and racing update sources

- **Severity:** major, frequent. **ARCHITECTURAL** (identity-keyed list model and
  a serial update context).
- **Symptom:**
  - A room appears twice or more ([element-web#14508](https://github.com/element-hq/element-web/issues/14508), 27 comments, 2020-2021;
    [element-web#17492](https://github.com/element-hq/element-web/issues/17492); [element-x-ios#1157](https://github.com/element-hq/element-x-ios/issues/1157) "Holes/gaps in room list due to
    duplicate room IDs").
  - A duplicate DM can't be deleted, and the second copy can't be tapped
    ([sliding-sync#325](https://github.com/matrix-org/sliding-sync/issues/325), [matrix-rust-sdk#2773](https://github.com/matrix-org/matrix-rust-sdk/issues/2773)).
  - Duplicates when searching ([element-x-ios#2526](https://github.com/element-hq/element-x-ios/issues/2526)).
  - Duplicates across midnight ([element-x-android#4986](https://github.com/element-hq/element-x-android/issues/4986)).
  - The filtered list doesn't react to taps ([element-x-ios#2254](https://github.com/element-hq/element-x-ios/issues/2254)).
  - The room list corrupts and freezes and needs a restart
    ([element-x-ios#2278](https://github.com/element-hq/element-x-ios/issues/2278)).
  - Duplicate e2e rooms in 2017 ([element-ios#918](https://github.com/element-hq/element-ios/issues/918)).
- **Root cause:**
  - **Racing updates in Element Web.** Two events raced in `RoomListStore`:
    updating the sticky room and recomputing the unfiltered list. "This rips out a
    lot of the possibilities for races by making a load of things synchronous"
    ([matrix-react-sdk#6391](https://github.com/matrix-org/matrix-react-sdk/pull/6391)).
  - **Positional diffs in Element X.** The SDK emits positional diffs (insert at
    index N), and the app keeps a cache. Two update sources (date-time ticker and
    list diffs) raced, producing incorrect indices
    ([element-x-android#6793](https://github.com/element-hq/element-x-android/pull/6793), May 2026).
  - **Workarounds instead of fixes.** Element X added duplicate-detection
    telemetry and silent removal ([element-x-android#5364](https://github.com/element-hq/element-x-android/pull/5364),
    [element-x-android#6006](https://github.com/element-hq/element-x-android/pull/6006)). The telemetry itself crashed before it could
    report ([element-x-android#6791](https://github.com/element-hq/element-x-android/pull/6791)). iOS had a "work around duplicated room
    list items" since 2023 ([element-x-ios#571](https://github.com/element-hq/element-x-ios/pull/571)).
  - **The SDK also emits duplicates.** The sliding-sync client in js-sdk needed
    "re-sending modified lists" ([matrix-js-sdk#3044](https://github.com/matrix-org/matrix-js-sdk/pull/3044)), and rust-sdk's space
    room list still emitted duplicate-causing updates in 2026
    ([matrix-rust-sdk#6042](https://github.com/matrix-org/matrix-rust-sdk/issues/6042)).
- **Triggers:** filter changes concurrent with updates, keyboard selection,
  tag changes (favourite), the day boundary, tombstones and dedupe, and SDK or
  server list operations (`ops`).
- **Affected:** element-ios 2017, element-web 2020-2021, Element X 2023-2026.
- **Invariant:**
  - The UI list is a snapshot array of room IDs produced by one serial actor.
  - Diffs to the view are computed by identity (`NSDiffableDataSource`-style or
    `CollectionDifference` keyed by room ID).
  - Every snapshot satisfies `Set(ids).count == ids.count`, as a `fault`-level log
    plus a hard assertion in tests.
  - No positional patches cross a thread or FFI boundary.
- **Regression test:**
  1. Stress: tuwunel with 300 rooms. nio sends random messages into random rooms
     at 20/s while Fabric toggles filters, favourites and searches, and the clock
     crosses midnight (injected clock).
  2. After 5 minutes, assert that every published snapshot had unique IDs and
     that the final list equals the expected order computed independently from the
     store.

## R5. One bad room or exception breaks the whole list (or sync)

- **Severity:** critical (whole app unusable), occasional. **ARCHITECTURAL** (fault
  isolation and lenient decoding).
- **Symptom:**
  - The room list stays empty or in placeholder state ([element-web#19373](https://github.com/element-hq/element-web/issues/19373)).
  - It won't populate ([element-web#23635](https://github.com/element-hq/element-web/issues/23635)).
  - Soft crashes in the room list ([element-web#19125](https://github.com/element-hq/element-web/issues/19125),
    [element-web#14092](https://github.com/element-hq/element-web/issues/14092)) and crashes while scrolling ([element-web#30267](https://github.com/element-hq/element-web/issues/30267),
    [element-web#30610](https://github.com/element-hq/element-web/issues/30610)).
  - The room list does not load after an update ([element-x-ios#743](https://github.com/element-hq/element-x-ios/issues/743)).
  - Invalid user IDs "break sync entirely" ([element-x-ios#761](https://github.com/element-hq/element-x-ios/issues/761)).
  - A custom join rule could not be serialized, so the sync service entered
    "offline mode" ([matrix-rust-sdk#5883](https://github.com/matrix-org/matrix-rust-sdk/issues/5883)).
  - A per-room lock got stuck locked ([element-web#17353](https://github.com/element-hq/element-web/issues/17353)).
- **Root cause:**
  - In [matrix-react-sdk#6939](https://github.com/matrix-org/matrix-react-sdk/pull/6939) the importance algorithm hard-coded a fixed set
    of notification categories and missed "unsent". One room with an unsent
    message caused a null-pointer exception, and the list was empty on every
    restart. The fix added the category but explicitly "doesn't ... fix the fact
    that an exception in the room list code causes everything to break".
  - In rust-sdk an unknown enum variant (`JoinRule::_Custom`) failed store
    serialization for one room and took down the whole sliding-sync loop.
- **Triggers:** unknown or custom enum values from servers or other clients,
  malformed IDs, new event types, unsent-message states, and rooms with missing
  `m.room.create`.
- **Invariant:**
  - Per-room fault isolation: computing one room's summary can fail only into a
    `degraded(roomId, reason)` row plus a `fault` log entry. The list and the sync
    loop continue.
  - All protocol enums have an `unknown(String)` case that round-trips through
    persistence.
  - Decoding failures of one event or one room never fail a sync batch.
- **Regression test:**
  1. A proxy injects into Fabric's sync: a room with `join_rule: "xyz.custom"`, a
     member event with an invalid user ID, an event missing `content`, and a room
     without `m.room.create`.
  2. Assert that all other rooms render and stay ordered, the bad rooms appear
     degraded (or hidden with a logged fault), the sync token advances, and
     restart works.
  3. Unit: any summary computation that throws produces a degraded row.

## R6. The list needs the network: empty or spinning offline, incomplete search without indication

- **Severity:** major, frequent. **ARCHITECTURAL** (local-first store).
- **Symptom:**
  - In airplane mode the app shows an empty, loading list forever
    ([element-x-ios#1257](https://github.com/element-hq/element-x-ios/issues/1257), [element-x-ios#1728](https://github.com/element-hq/element-x-ios/issues/1728)).
  - Opening a room blocks on the network and wedges the app
    ([element-x-ios#3772](https://github.com/element-hq/element-x-ios/issues/3772): "opening a room from the roomlist should never ever
    block on network activity").
  - Search misses rooms because the sliding-sync `all_rooms` list hasn't caught
    up, with no indication ([element-x-ios#1203](https://github.com/element-hq/element-x-ios/issues/1203)).
  - The account avatar isn't cached offline ([element-x-ios#550](https://github.com/element-hq/element-x-ios/issues/550)).
  - Cold start is slower ([element-x-android#1902](https://github.com/element-hq/element-x-android/issues/1902)).
  - The screen is blank at launch when the server expired the sliding-sync session
    after 7 days of the app being frozen ([element-x-android#7692](https://github.com/element-hq/element-x-android/pull/7692), 2026).
- **Root cause:** sliding sync made the server the source of list membership and
  order. Early Element X kept little or no local room cache, and a reset or
  expired session wiped list state until the server re-sent it.
- **Invariant:**
  - The full set of the account's rooms with summaries is persisted locally and
    rendered from disk on launch with zero network I/O.
  - List completeness is an explicit state (`fresh | catchingUp(since:) | stale`)
    shown in the UI and attached to search results.
  - Expired sync positions trigger a background catch-up that never clears the
    rendered list.
- **Regression test:**
  1. Fabric syncs 200 rooms. Quit. Block all network (proxy refuses connections)
     and relaunch.
  2. Assert the full list renders within 300 ms of launch, search finds any room
     by name, opening a room shows cached timeline, and the UI shows
     "offline/stale".
  3. Proxy returns `M_UNKNOWN_POS` or an invalid `since`: the list stays visible
     during re-sync.

## R7. Performance: full recompute per sync, main-thread sorting, unbatched bursts, scroll jank

- **Severity:** major (core to Fabric's "super performant" requirement), frequent.
  **ARCHITECTURAL** (incremental computation and rendering pipeline).
- **Symptom:**
  - element-ios rebuilt all room sections on almost every sync: "refreshRoomsSections:
    Done in 1107ms" on the main thread ([element-ios#3777](https://github.com/element-hq/element-ios/issues/3777)). It was moved to a
    background thread as a partial fix ([element-ios#4441](https://github.com/element-hq/element-ios/pull/4441)).
  - Element Web reordered 30 s late ([element-web#8184](https://github.com/element-hq/element-web/issues/8184), fixed by debounce in
    [matrix-react-sdk#2612](https://github.com/matrix-org/matrix-react-sdk/pull/2612)). It was slow after viewing a room
    ([element-web#9296](https://github.com/element-hq/element-web/issues/9296)).
  - The "new room list" rewrite had large-account performance stages
    ([element-web#14035](https://github.com/element-hq/element-web/issues/14035)).
  - Filtering was "painfully slow" ([element-web#14750](https://github.com/element-hq/element-web/issues/14750)).
  - After being offline, thousands of updates "overwhelm the dispatcher"
    ([element-web#15989](https://github.com/element-hq/element-web/issues/15989)).
  - Incremental sync trickles in and the list bounces for 20-30 s
    ([element-web#27360](https://github.com/element-hq/element-web/issues/27360)).
  - Laggy scrolling ([element-web#21262](https://github.com/element-hq/element-web/issues/21262), [element-web#32860](https://github.com/element-hq/element-web/issues/32860)), blur at
    5 FPS ([element-web#19013](https://github.com/element-hq/element-web/issues/19013)), and a 2026 performance regression
    ([element-web#34421](https://github.com/element-hq/element-web/issues/34421)).
  - Element X: 5-10 s to show the list after a regression
    ([element-x-ios#2994](https://github.com/element-hq/element-x-ios/issues/2994)); scroll at 10 FPS after local sorting
    ([element-x-ios#3035](https://github.com/element-hq/element-x-ios/issues/3035)); filters taking 2-3 s ([element-x-ios#3008](https://github.com/element-hq/element-x-ios/issues/3008));
    super slow pagination ([element-x-ios#4897](https://github.com/element-hq/element-x-ios/issues/4897)).
- **Root cause:**
  - The whole list was recomputed per update.
  - Expensive per-row work happened at render time (member lookups for the
    preview sender, see [matrix-rust-sdk#2535](https://github.com/matrix-org/matrix-rust-sdk/issues/2535)).
  - Work ran on the UI thread, with no coalescing.
  - The view wasn't virtualized ([element-android#3092](https://github.com/element-hq/element-android/pull/3092) moved to paged lists;
    [element-x-android#1920](https://github.com/element-hq/element-x-android/pull/1920) added incremental loading). In 2017 React was
    sidestepped for performance ([matrix-react-sdk#807](https://github.com/matrix-org/matrix-react-sdk/pull/807)).
- **Triggers:** large accounts (1000+ rooms), catch-up after sleep, spaces with
  many rooms, filters, and logging enabled.
- **Invariant:**
  - Room-list maintenance is incremental: O(k log n) per sync for k changed rooms,
    computed off the main thread.
  - Updates are coalesced to at most one view update per display frame and batched
    during catch-up.
  - The view is an `NSTableView` or `List` with cell reuse, and row view models
    are precomputed value types (no store access during layout).
  - A performance test fails CI if processing a sync touching 500 rooms takes more
    than 50 ms on the reference machine, or if any frame exceeds 16 ms while
    scrolling 5000 rooms.
- **Regression test:**
  1. Seed tuwunel with 3000 rooms. nio generates a burst of 5000 events across
     1000 rooms while Fabric is offline.
  2. Reconnect. Assert Fabric applies the catch-up with at most N list publishes
     (coalesced), the main thread is never blocked for more than 16 ms (signpost
     intervals), and the final order matches.

## R8. Room display name and avatar wrong (heroes, empty names, left members, aliases), stale until cache clear

- **Severity:** major, frequent. Mostly local logic, but it depends on M1-style
  correct state.
- **Symptom:**
  - "Random Participant and 3788 Others" instead of the room name, fixed by
    clearing the cache ([element-web#8246](https://github.com/element-hq/element-web/issues/8246), open since 2019 with 24 comments).
  - "Empty Room" for a non-empty 1:1 chat ([element-web#7982](https://github.com/element-hq/element-web/issues/7982)).
  - Names not updated ([element-web#17480](https://github.com/element-hq/element-web/issues/17480)).
  - A group DM with an empty name field shows a blank name, contrary to spec
    ([element-web#31276](https://github.com/element-hq/element-web/issues/31276), 2025).
  - Rooms not falling back to `m.room.canonical_alias` ([element-x-ios#3262](https://github.com/element-hq/element-x-ios/issues/3262)).
  - A DM that previously had a third user loses its avatar after cache clear
    ([element-x-android#3581](https://github.com/element-hq/element-x-android/issues/3581)).
  - DMs show your own avatar ([element-web#7235](https://github.com/element-hq/element-web/issues/7235)) or a random member's
    ([element-web#9929](https://github.com/element-hq/element-web/issues/9929)).
  - DMs listed as "Unnamed room" in the space summary ([element-web#19256](https://github.com/element-hq/element-web/issues/19256)).
  - The room name is missing after being kicked and rejoining
    ([element-web#16821](https://github.com/element-hq/element-web/issues/16821)).
  - A DM labelled with the user ID of someone who left ([element-web#34749](https://github.com/element-hq/element-web/pull/34749)).
- **Root cause:** the name algorithm ran on partial state (lazy-loaded heroes,
  missing name events after bad syncs, see the membership report M1). It ran in
  different code paths for list vs header vs notifications, and did not treat
  empty strings as absent.
- **Invariant:**
  - One `displayName(room)` implements the spec algorithm:
    1. a non-empty `m.room.name`
    2. else the canonical alias
    3. else heroes, excluding self (from the summary `m.heroes` plus our member
       state), formatted with counts
    4. else "Empty room (was …)" using left members
  - It is recomputed when any input changes and used everywhere (list, header,
    notification, Spotlight).
- **Regression test:**
  1. tuwunel: room with `name=""`, alias `#a:localhost` and 3 members. Expected
     "#a:localhost". Remove the alias: "Alice, Bob and 1 other".
  2. DM where Bob left: "Empty room (was Bob)".
  3. Fabric with lazy-loading and an empty cache yields identical names to a full
     member load.

## R9. Filters, sections, tags and metaspaces disagree; aggregate badges don't match visible rows

- **Severity:** major, frequent. **ARCHITECTURAL** in that filters and badges must
  be one query layer.
- **Symptom:**
  - The Favourites and People metaspaces are empty ([element-web#20070](https://github.com/element-hq/element-web/issues/20070)) or
    contain the wrong rooms ([element-web#20664](https://github.com/element-hq/element-web/issues/20664)).
  - Favourites don't update when a favourite is added ([element-web#22156](https://github.com/element-hq/element-web/issues/22156)).
  - The Favourites badge counts a non-favourite ([element-web#24474](https://github.com/element-hq/element-web/issues/24474)).
  - A stuck count on the Favourites header with no unread room
    ([element-web#26945](https://github.com/element-hq/element-web/issues/26945)).
  - Contradictory badges ([element-web#20372](https://github.com/element-hq/element-web/issues/20372)), and the metaspace count doesn't
    update ([element-web#25679](https://github.com/element-hq/element-web/issues/25679)).
  - "Show all rooms in Home" ignored ([element-web#20250](https://github.com/element-hq/element-web/issues/20250),
    [element-android#6665](https://github.com/element-hq/element-android/issues/6665)).
  - Switching spaces doesn't filter ([element-android#4131](https://github.com/element-hq/element-android/issues/4131)), and joining a
    room in a space still shows it in Home ([element-web#19025](https://github.com/element-hq/element-web/issues/19025)).
  - The People filter is empty although DMs exist ([element-x-ios#3269](https://github.com/element-hq/element-x-ios/issues/3269)).
  - Favourites broken after the redesign ([element-desktop#2627](https://github.com/element-hq/element-desktop/issues/2627)).
  - Tag drag-and-drop is glitchy ([element-web#6369](https://github.com/element-hq/element-web/issues/6369), [element-web#3280](https://github.com/element-hq/element-web/issues/3280)),
    and favourite changes are slow ([element-web#11939](https://github.com/element-hq/element-web/issues/11939)).
- **Root cause:**
  - Each filter or section maintained its own cached membership, recalculated on
    different triggers.
  - Badge aggregation summed a different set than the one displayed.
  - Filters depended on DM-ness from `m.direct` (see the membership report M5).
- **Invariant:**
  - Filters are composable predicates (`isDM`, `hasTag(t)`, `inSpace(s)`,
    `isUnread`, `isInvite`) evaluated over the same summary store.
  - A section's badge is computed from exactly the rows the section shows, using
    the same predicate.
  - Tag changes apply via local echo to the summary immediately and reconcile with
    account data.
- **Regression test:**
  1. tuwunel: 20 rooms with mixed tags, DMs and spaces. For each filter
     combination, assert the rows equal an independent SQL query over raw state.
  2. Assert section badges equal the sum over displayed rows.
  3. Unfavourite a room, then nio sends a message to it: the Favourites badge
     must not change.

## R10. Server-windowed (sliding sync) lists: incomplete, reload loops, missing rooms, required_state changes ignored

- **Severity:** major, frequent in Element X 2023-2025. **ARCHITECTURAL** (sync
  model).
- **Symptom:**
  - The list reloads in a tight loop when scrolling ([element-x-ios#885](https://github.com/element-hq/element-x-ios/issues/885)).
  - Rooms didn't get subscribed, so the timeline was dead
    ([element-x-ios#1242](https://github.com/element-hq/element-x-ios/issues/1242)).
  - Some rooms never get sent via sliding sync after a leave/rejoin, so mentions
    are missed ([synapse#17781](https://github.com/element-hq/synapse/issues/17781)).
  - Rooms with newly requested `required_state` aren't sent until other activity
    ([synapse#18844](https://github.com/element-hq/synapse/issues/18844)), and a client migration was needed to expire sessions
    ([element-x-ios#4482](https://github.com/element-hq/element-x-ios/pull/4482)).
  - Every response re-sends the whole list in obsolete `ops`, wasting bandwidth
    ([synapse#18517](https://github.com/element-hq/synapse/issues/18517)).
  - Changing `required_state` re-sends timelines ([sliding-sync#354](https://github.com/matrix-org/sliding-sync/issues/354)).
  - Invites not returned ([sliding-sync#66](https://github.com/matrix-org/sliding-sync/issues/66)).
  - Login takes 30-40 s on accounts with token expiry ([element-x-ios#1554](https://github.com/element-hq/element-x-ios/issues/1554)).
- **Root cause:** list correctness was delegated to a server-side window with
  connection state (`pos`). Server bugs, connection expiry and request-shape
  changes all surfaced as client list bugs. Clients had to debounce subscriptions
  to visible rooms ([element-x-android#3491](https://github.com/element-hq/element-x-android/pull/3491)) and tune batch sizes
  ([matrix-rust-sdk#2450](https://github.com/matrix-org/matrix-rust-sdk/pull/2450)).
- **Invariant:**
  - Fabric's complete room list and per-room summary state are maintained locally
    regardless of sync protocol. Windowing (if SSS is used) is only a
    prioritisation hint.
  - A versioned "required state schema" bump triggers a one-off full state refresh.
  - Each room's summary records the last sync position that touched it, to detect
    starvation.
- **Regression test:** run the room list suite in both sync v2 and simplified
  sliding sync modes against tuwunel (MSC4186 endpoint available). Then:
  1. Leave and rejoin a room on nio while Fabric is logged out, log Fabric in, and
     assert the room is listed.
  2. Bump Fabric's required-state schema between runs: all rooms get the new state
     without activity.

## R11. Interaction instability: list reorders under the pointer, selection lags timeline load, search box resets

- **Severity:** major (UX correctness), frequent. Local, but the list model must
  support deferred reordering.
- **Symptom:**
  - Alt-up/down navigates into a reordering list ([element-web#49](https://github.com/element-hq/element-web/issues/49), 2015).
  - Rooms move while hovering ([element-web#7917](https://github.com/element-hq/element-web/issues/7917)).
  - The "sticky room" design was confusing ([element-web#16127](https://github.com/element-hq/element-web/issues/16127)), with annoying
    jumps under "unread first" ([element-web#15663](https://github.com/element-hq/element-web/issues/15663),
    [element-web#13565](https://github.com/element-hq/element-web/issues/13565)).
  - A room jumps up and hides recent messages ([element-web#28374](https://github.com/element-hq/element-web/issues/28374)).
  - Bouncing rooms caused by read receipts ([element-web#14557](https://github.com/element-hq/element-web/issues/14557)).
  - Clicking a room doesn't take effect until its timeline loads
    ([element-web#32574](https://github.com/element-hq/element-web/issues/32574)).
  - Ctrl+K closes if you type too fast ([element-web#28657](https://github.com/element-hq/element-web/issues/28657)).
  - The list is empty after cancelling search ([element-x-ios#2040](https://github.com/element-hq/element-x-ios/issues/2040)).
  - Search selection jumps to a space ([element-web#19223](https://github.com/element-hq/element-web/issues/19223)), and breadcrumbs
    need two clicks ([element-web#18032](https://github.com/element-hq/element-web/issues/18032)).
- **Invariant:**
  - Selecting a room is synchronous: the room view renders from cached timeline
    immediately, and loading happens behind it.
  - While the pointer is over the list or keyboard navigation is active, reorders
    are queued and applied as animated moves when interaction ends. The selected
    room never moves under the cursor.
  - Search text state is owned by the view and never reset by data updates.
- **Regression test (UI-level):** with 50 rooms, script a hover over row 5 while
  nio sends messages to rooms below. Assert row 5's room ID is unchanged until
  hover ends, then the list reaches the correct order. Assert that selecting a
  room posts the room view's first frame within 100 ms with cached data.

## R12. Room-level status (unsent or failed messages, invites, calls) not surfaced in the list

- **Severity:** major (user unaware a message never sent). Local.
- **Symptom:**
  - No indicator of pending unsent messages ([element-web#1351](https://github.com/element-hq/element-web/issues/1351), 2016).
  - An error icon for unsent messages had to be re-added in the new list
    ([element-web#14181](https://github.com/element-hq/element-web/issues/14181)).
  - Element X didn't tell you a message was stuck unsent ([element-x-ios#3698](https://github.com/element-hq/element-x-ios/issues/3698),
    2025).
  - The unsent category crashed the whole list ([matrix-react-sdk#6939](https://github.com/matrix-org/matrix-react-sdk/pull/6939)).
  - The failed-message notice wasn't visible when viewing another space or with
    the panel collapsed ([element-web#18891](https://github.com/element-hq/element-web/issues/18891), [element-web#18890](https://github.com/element-hq/element-web/issues/18890)).
- **Invariant:** `RoomSummary` carries `sendQueueState` (none, pending, failed),
  the list shows it, global UI aggregates failures, and space filters never hide a
  failure.
- **Regression test:** proxy blocks `/send`. Fabric sends in room R while viewing
  space S, which doesn't contain R. Assert R shows the failed badge and a global
  indicator appears.
