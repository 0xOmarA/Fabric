# Failure modes: unread counts, badges and read receipts

Domain: unread-counts-badges-receipts. Group: notifications. Researched 2026-10-02 against the
harvested corpus of 21 Element/Matrix repositories.

Unread state is the other half of "I missed a message". A room that looks read when it is not hides
messages; a room stuck unread trains the user to ignore badges. Each mode below ends with a design
invariant and a regression test against tuwunel with matrix-nio/vodozemac peers. Tests that need a
killed process, a delayed or mutated server response or a skewed clock are marked
**[fault injection]**.

## Overview

The digest matched 2,385 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1081 | synapse | 55 |
| element-ios | 216 | matrix-js-sdk | 52 |
| matrix-react-sdk | 189 | matrix-ios-sdk | 41 |
| element-android | 188 | element-meta | 30 |
| element-x-ios | 138 | element-desktop | 18 |
| matrix-rust-sdk | 121 | hydrogen-web | 16 |
| element-x-android | 120 | sygnal / sliding-sync | 8 / 5 |
| riot-android | 99 | element-call / MAS / vodozemac | 3 / 3 / 2 |

By year: 2015=19, 2016=135, 2017=187, 2018=117, 2019=213, 2020=232, 2021=222, 2022=333, 2023=323,
2024=239, 2025=145, 2026=220.

The web stack (element-web plus matrix-react-sdk plus matrix-js-sdk: 1,322 items) dominates. Part of
that is the regex catching words like "unreadable", but most of it is real. Element Web refetches
history on every launch, so any mistake in deriving unread state from receipts repeats on every
restart, as its own epic explains (element-web#24392).

Several of the highest-signal items are not user reports at all. They are flaky Playwright tests from
Element's read-receipts suite: element-web#27714 (359 comments), #28815 (193), #27780 (179), #28578,
#28767, #28998. The unread logic depends on the arrival order of asynchronous events, so even its own
tests cannot pin it down. Fabric's tests need to be deterministic, which only works if unread state is
a function of stored facts.

How it evolved:

- **2015 to 2017.** Element Web counts unread events on the client and gets stuck on hidden events,
  joins, redactions and out-of-order events (element-web#169, #747, #789, #4336, #4947). A 2017
  metabug calls room unread counts "unreliable" (element-web#3363). Read receipts fire on idle windows
  (element-web#408).
- **2018 to 2021.** Reactions and edits create stuck unreads (element-web#9789, #10208); call
  hangups count as unread (element-web#7941, #15393); E2EE badges are wrong after gappy syncs
  (element-web#17223); spaces add aggregate badges that contradict each other (element-web#20372).
- **2022 to 2023.** Threads arrive with threaded receipts (MSC3771) and server thread counts (MSC3773).
  Stuck unreads explode: "Stuck notifications" becomes a Z-Chronic epic with 178 comments
  (element-web#24392). It identifies spec-level causes (no defined event order, MSC4033; which thread a
  root belongs to, MSC4037; identifying an event's thread, MSC4023).
- **2023 to 2026.** Element X computes some state client side and hits the same problems
  (element-x-ios#1479, #2375), plus a badge driven by server counts that is "chaos"
  (element-x-ios#2066) and still wrong in 2026 (element-x-ios#3151, 63 comments). Synapse's count
  bugs are finally root-caused in 2026 (synapse#19785, #20237, #20238, #20109, #19909). Element X
  switches the app badge to local counting in September 2026 (element-x-ios#6187), after moving
  unread computation into its event cache (matrix-rust-sdk#4113, #6253, #6344).

## Failure modes, ordered by severity times frequency

| # | Mode | Severity | Architectural |
|---|---|---|---|
| U1 | Server-computed counts trusted, though wrong for E2EE and buggy | critical | yes |
| U2 | No persisted event order, so receipts are ambiguous | critical | yes |
| U3 | Thread assignment and threaded receipts produce stuck unreads | major | yes |
| U4 | Each feature has its own definition of "unread" | major | yes |
| U5 | Receipts and counts not committed atomically with the sync token | major | yes |
| U6 | Gappy syncs treated as complete history | major | yes |
| U7 | Decryption changes not propagated to counts | major | yes |
| U8 | Several aggregation engines produce contradictory badges | major | yes |
| U9 | Receipts lost, rejected or sent wrongly | major | yes |
| U10 | Read marker and receipt confusion; markers jump or vanish | minor | no |
| U11 | Room lifecycle (upgrades, leaves, ignored users) leaves phantom counts | minor | no |
| U12 | Receipt and unread processing is slow and floods the UI | major | yes |
| U13 | Manual "mark as unread" flag conflicts with computed unread | minor | no |

---

### U1. Server-computed counts trusted, though wrong for E2EE and buggy

**Symptom.** The app icon badge is stuck on, stuck off, flickers, or grows forever regardless of what
the user reads (element-x-ios#2066, "chaos"; #3151, 63 comments, open since 2024; #4365; #4711). After
a 2026 server change the badge disappears entirely because pushes no longer carry a count
(element-x-ios#6178). Switching Element Web to simplified sliding sync gives hundreds of unread rooms
that "mark all as read" cannot clear, and they come back after restart (element-web#29709). Rooms show
unread after a display name change (synapse#17764) or have counts cleared by an avatar change
(synapse#16373).

**Root cause.** Two problems stacked. First, the server cannot compute counts for encrypted rooms: it
cannot see mentions or keywords, and Element's own Synapse issue admits "correctly computing unread
counts in an E2EE environment is not fully possible backend side" (synapse#16904, citing MSC4076).
Second, Synapse's counting has its own bugs. Counts come from `event_push_summary` rows rotated by a
30-second background job and topped up from `event_push_actions`. If a user read a room before its
first rotation, the receipt position was dropped and highlights were re-counted on every rotation,
growing the badge without bound (synapse#19785, 2026). One room's up-to-date summary hid every other
room's main timeline counts because they shared the `"main"` thread id (synapse#20237). Summaries
without a recorded receipt were trusted for up to 30 s after a newer receipt (synapse#20238). Main
timeline counts leaked into a thread depending on unordered SQL results (synapse#20109). Invites from
ignored users were counted in the badge although no sync API ever shows them (synapse#19909). Left
rooms were counted until a fix that was then reverted with a performance change (synapse#16954,
#16979). Purges and retention left inflated counts (synapse#19834, #1622, #10787). Redactions did not
reduce counts (synapse#15698). Synapse did not put the count in the same sync as the event for some
rules, against the spec (synapse#18111). The SSS implementation did not provide notification counts at
all for a long time (synapse#17546, #18290). Clients mitigated with a hidden "mark all rooms as read"
developer option (matrix-rust-sdk#6550) and by sending extra receipts just to make Synapse recompute
(matrix-rust-sdk#6837).

**Triggers.** Encrypted rooms; users with many rooms; reading before the summary job runs; ignored
users; leaving rooms; switching sync APIs; non-Synapse servers with their own approximations.

**Affected.** Every client that used `unread_notifications` or the push `counts.unread` for badges:
element-ios, element-x-ios 2023 to 2026, element-web with SSS 2025; Synapse 2016 to 2026.

**Fix history.** Server patches one by one, clients patched around them, and finally the
architectural fix: compute locally (element-x-ios#6187, September 2026). Three years of a broken badge
on Element's flagship client.

**Evidence.**
https://github.com/element-hq/element-x-ios/issues/2066,
https://github.com/element-hq/element-x-ios/issues/3151,
https://github.com/element-hq/element-x-ios/issues/6178,
https://github.com/element-hq/element-x-ios/pull/6187,
https://github.com/element-hq/synapse/issues/16904,
https://github.com/element-hq/synapse/pull/19785,
https://github.com/element-hq/synapse/pull/20237,
https://github.com/element-hq/synapse/pull/20238,
https://github.com/element-hq/synapse/issues/19909,
https://github.com/element-hq/element-web/issues/29709

**Classification.** ARCHITECTURAL. It decides what the source of truth for counts is.

**Invariant.** Unread, notification and highlight counts per room and thread, and every aggregate
badge, are computed locally from stored events, stored receipts and locally evaluated push rules on
decrypted content. Server `unread_notifications`, `unread_thread_notifications` and push `counts` are
never used for encrypted rooms and never override a local value. They may only seed a lower bound for
an unencrypted room whose history Fabric has not stored.

**Regression test [fault injection].** In an encrypted and an unencrypted room, nio sends messages,
mentions and a display-name change. The proxy rewrites every sync response to set
`unread_notifications` to `{notification_count: 99, highlight_count: 42}`. Assert Fabric's per-room
counts and dock badge equal the oracle computed from what nio sent and what Fabric's user read, and
are unaffected by the injected values.

---

### U2. No persisted event order, so receipts are ambiguous

**Symptom.** Receipts do not advance; rooms stay unread until refresh (element-web#789, 2016); read
receipts shift backwards in the timeline (element-web#21016); counts jump up and down after entering
or scrolling a room (element-web#24392); receipts appear for users before they joined
(matrix-rust-sdk#6491); the timeline shows the wrong latest receipt (matrix-rust-sdk#4517).

**Root cause.** A receipt says "read up to event X". Interpreting it needs a total order of events,
which the spec does not define (MSC4033). Element Web mixed sync order and timestamps. The js-sdk
appended late-arriving old events to the end of the live timeline, so the client's idea of "latest"
disagreed with the server's and the server ignored the client's receipt (element-web#789). The rust
SDK picked "a" receipt for the user and hoped it was the newest, though receipts can arrive before or
after their event and one receipt EDU can carry several receipts for the same user
(matrix-rust-sdk#2978, which switched to sync order in an in-memory cache and noted that the order
should really be persisted). It also had to forbid the read marker going backwards
(matrix-rust-sdk#1233).

**Triggers.** Federation delays delivering old events late; receipts before events; backfill; gappy
syncs; multiple receipt types for the same user.

**Affected.** element-web 2016 to 2026, matrix-rust-sdk 2022 to 2026.

**Evidence.**
https://github.com/element-hq/element-web/issues/789,
https://github.com/element-hq/element-web/issues/21016,
https://github.com/element-hq/element-web/issues/24392,
https://github.com/matrix-org/matrix-rust-sdk/pull/2978,
https://github.com/matrix-org/matrix-rust-sdk/pull/1233,
https://github.com/matrix-org/matrix-rust-sdk/issues/4517,
https://github.com/matrix-org/matrix-rust-sdk/issues/6491

**Classification.** ARCHITECTURAL. It is a data-model property of the timeline store.

**Invariant.** Every stored event has a persisted, room-local order key consistent with the order the
server returned it in (sync and pagination), with explicit gap markers. A receipt is resolved to an
order position when its event is known, and stored unresolved until then. For each (user, receipt
type, thread), the effective receipt position never decreases. "Unread" means "after the effective
receipt position in this order".

**Regression test [fault injection].** The proxy delays the timeline containing event E while
delivering Fabric's own receipt for E from a second nio session first. Assert the room is read once E
arrives. Then send an older receipt for an earlier event; assert the effective position does not move
back. Then make tuwunel deliver a federated-style late event (send via a second user with a delayed
proxy); assert its order key places it consistently and counts match the oracle.

---

### U3. Thread assignment and threaded receipts produce stuck unreads

**Symptom.** Rooms with threads cannot be persistently cleared; unreads return after reload
(element-web#21114, #25806). Badges from threads never clear (element-web#19770, S-Critical;
element-ios#6524, Z-Chronic). A badge shows although every thread was read on another device
(element-web#21481). A ping in a thread followed by a normal message turns the room from red to grey
(element-web#25523). Unread counts stuck "because of threads" with no way to find the unread message
(element-web#25521). Element Android's threaded receipt work caused receipts from the background and
auto-dismissed notifications (element-android#7643).

**Root cause.** With MSC3771, a receipt applies to one thread (or is unthreaded). Clients must decide
which thread every event belongs to, including the thread root and relations to it, and the spec got
the root wrong (MSC4037). Edits and reactions of threaded events belong to the thread but carry no
thread marker, so the server rejected main-thread receipts on them (matrix-rust-sdk#6322). Implicit
receipts on threaded events were wrongly used for the main timeline (matrix-rust-sdk#6320). Synapse did
not return an unthreaded receipt in later syncs in some rooms (synapse#17247, open). Element Web kept
one timeline per thread plus the main one, and refetched all of it on every launch, so any bug struck
again at each restart (element-web#24392).

**Triggers.** Thread roots; reactions or edits to threaded messages; redactions in threads; reading a
thread on another device; restart.

**Affected.** element-web 2021 to 2026, element-ios 2022, element-android 2022, matrix-rust-sdk 2024
to 2026, Synapse 2024.

**Evidence.**
https://github.com/element-hq/element-web/issues/24392,
https://github.com/element-hq/element-web/issues/21114,
https://github.com/element-hq/element-web/issues/19770,
https://github.com/element-hq/element-web/issues/21481,
https://github.com/element-hq/element-web/issues/25523,
https://github.com/element-hq/element-ios/issues/6524,
https://github.com/element-hq/synapse/issues/17247,
https://github.com/matrix-org/matrix-rust-sdk/pull/6320,
https://github.com/matrix-org/matrix-rust-sdk/pull/6322

**Classification.** ARCHITECTURAL. Thread membership must be a stored property of each event.

**Invariant.** Each stored event is assigned exactly one thread (main or a root event ID) when stored,
following the spec's rules including relations to threaded events (an edit or reaction inherits its
target's thread; a thread root is in the main timeline). Receipts are stored per (user, type, thread);
an unthreaded receipt applies to every thread at its order position. Room unread is the union of main
and thread unread. "Mark room as read" sends one unthreaded receipt at the newest event.

**Regression test.** Port Element Web's read-receipts scenarios to tuwunel plus nio: thread root read
in thread view; reaction to a threaded message; edit in a thread; redaction of the latest threaded
message; reading a thread on a second nio session as Fabric's user. For each, assert counts equal the
oracle both before and after restarting the app and after a handover to the agent.

---

### U4. Each feature has its own definition of "unread"

**Symptom.** Rooms marked unread by joins, leaves and nick changes (element-web#169 2015, #812 2016,
#2321 2016; hydrogen-web#455 2021; synapse#17764 2024; element-x-android#2623 2024). Call hangups count
as unread and stay (element-web#7941 2018, #15393 2020). Rooms stuck unread because the latest events
are hidden and no receipt can be placed on them (element-web#4947 2017, #4336 2017;
element-x-ios#1479 2023). Reactions make rooms stuck unread (element-web#9789, #10208, 2019). Custom
event types count (element-web#31093, 2025). Notification counts and unread dots disagree
(element-x-android#3184, #2090).

**Root cause.** The room-list bold state, the count, the notification decision and the receipt
target each used a different idea of which events matter. Element Web assumed "if the receipt is not
on an event in memory, the room is unread", which fails when all loaded events are hidden
(element-web#4947). The rust SDK refused to put receipts on invisible events, then needed special code
so hidden trailing events would not keep a room unread (matrix-rust-sdk#2901, and react-sdk#3059 in
2019 for the same thing on web). The rust SDK found that the push rules on the reporter's account
marked display-name changes as notify, so Element X showed those rooms as unread while Element Web,
using its own heuristic, did not (matrix-rust-sdk#4076).

**Triggers.** State-only activity; hidden event types; reactions, edits, redactions; bridges and bots
sending custom types.

**Affected.** element-web 2015 to 2025, hydrogen-web 2021, element-x-ios and element-x-android 2023 to
2025, Synapse 2024.

**Evidence.**
https://github.com/element-hq/element-web/issues/4947,
https://github.com/element-hq/element-web/issues/4336,
https://github.com/element-hq/element-web/issues/7941,
https://github.com/element-hq/element-web/issues/15393,
https://github.com/element-hq/element-x-ios/issues/1479,
https://github.com/matrix-org/matrix-rust-sdk/pull/2901,
https://github.com/matrix-org/matrix-rust-sdk/pull/4076,
https://github.com/element-hq/hydrogen-web/issues/455,
https://github.com/element-hq/synapse/issues/17764,
https://github.com/element-hq/element-web/issues/31093

**Classification.** ARCHITECTURAL. One shared definition used by every consumer.

**Invariant.** One function classifies each event as counting or not counting toward "unread", and
one push rule evaluation decides notification and highlight. The room list, counts, notifications and
receipt sending all use these. Marking a room read places the receipt on the newest event in the room
whatever its type, so trailing hidden events never keep a room unread.

**Regression test.** nio sends a message, then a reaction, an edit, a display-name change and a call
hangup. Fabric reads the room. Assert the room is read and the receipt targets the newest event. In a
fresh read room, nio changes display name only; assert the room does not become unread.

---

### U5. Receipts and counts not committed atomically with the sync token

**Symptom.** Read rooms become unread again after refresh, logout and login, or restart
(element-web#23622, #21114, #25806, #26584; riot-android#1650 in 2017). Counts double on startup
(element-web#25803) or climb "from zero through the roof" (element-web#25479). Receipt bookkeeping
crashes or corrupts under concurrent writes (element-ios#645 in 2016; matrix-ios-sdk#1904 in 2025).

**Root cause.** The sync token and the data derived from the same response were persisted
separately. js-sdk's `ReceiptAccumulator` keyed receipts by user only, so `m.read.private` overwrote
`m.read`; the client saved the incomplete receipts together with the newer sync token, so after a
restart the lost receipt was never sent again (matrix-js-sdk#5540, 2026). matrix-ios-sdk raced
multiple commits of receipts to its file store (matrix-ios-sdk#1904). Counts adjusted on decryption
were then adjusted again on reload (element-web#25803).

**Triggers.** Restart soon after a sync; concurrent receipt updates; both receipt types for the same
user; crash during persistence.

**Affected.** riot-android 2017, element-ios 2016, element-web 2022 to 2023, matrix-ios-sdk 2025,
matrix-js-sdk 2026.

**Evidence.**
https://github.com/matrix-org/matrix-js-sdk/issues/5540,
https://github.com/matrix-org/matrix-ios-sdk/pull/1904,
https://github.com/element-hq/element-web/issues/23622,
https://github.com/element-hq/element-web/issues/25803,
https://github.com/element-hq/element-web/issues/25479,
https://github.com/element-hq/riot-android/issues/1650,
https://github.com/element-hq/element-ios/issues/645

**Classification.** ARCHITECTURAL. Persistence and transaction boundaries.

**Invariant.** Each sync response (timeline, state, receipts of all types, account data, to-device
results) and the new `next_batch` commit in one SQLite transaction, under the fencing token of the
lease (see notifications N3). Counts are derived values that can be recomputed from stored facts at
any time, and a recomputation after restart gives exactly the values shown before.

**Regression test [fault injection].** While nio sends messages and both `m.read` and `m.read.private`
receipts from a second session as Fabric's user, kill -9 the sync owner at 100 random points. After
each restart, assert stored counts equal a full recomputation and equal the oracle, and that no receipt
present on the server is missing locally.

---

### U6. Gappy syncs treated as complete history

**Symptom.** After a night offline, mention counts and the notification list are wrong in the morning
(element-web#17223, open since 2021). A gappy sync makes unread counts decrease
(matrix-rust-sdk#6284). The indexer badges old events because "has the user read this?" assumed the
whole timeline between the receipt and the event was known (matrix-react-sdk#4414). A desktop app
started after weeks shows counts that keep rising for minutes (element-web#26649).

**Root cause.** A limited timeline in sync leaves a gap. Clients counted only what they had loaded,
so the count was too low and mentions in the gap were never evaluated. The rust SDK's unread
computation relies on the linked chunk being loaded back to the receipt; it first added a
non-decreasing hack (matrix-rust-sdk#6284), then removed it in favour of bounded automatic
back-pagination (matrix-rust-sdk#6337, #6344, 2026).

**Triggers.** Long offline periods; busy rooms; servers with small timeline limits; sliding sync with
small `timeline_limit`.

**Affected.** element-web 2020 to 2026, matrix-rust-sdk 2026.

**Evidence.**
https://github.com/element-hq/element-web/issues/17223,
https://github.com/matrix-org/matrix-react-sdk/pull/4414,
https://github.com/matrix-org/matrix-rust-sdk/pull/6284,
https://github.com/matrix-org/matrix-rust-sdk/pull/6344,
https://github.com/element-hq/element-web/issues/26649

**Classification.** ARCHITECTURAL. Gap tracking in the store and a gap-filling policy.

**Invariant.** If the stored timeline between the effective receipt and the newest event contains a
gap, the count is flagged as a lower bound ("50+"), never shown as exact and never decreased because of
the gap. A bounded background back-pagination fills gaps for rooms with unread activity, newest rooms
first, and only then are counts marked exact and mentions in the gap evaluated (with the notification
catch-up policy deciding whether they post).

**Regression test [fault injection].** Configure a small timeline limit (or have the proxy truncate
timelines and set `limited: true`). Keep Fabric offline while nio sends 100 messages including 3
mentions. On resume, assert the displayed count is a lower bound until back-pagination completes, then
exactly 100 with highlight 3, without ever showing a smaller exact value.

---

### U7. Decryption changes not propagated to counts

**Symptom.** In encrypted rooms the room list needs a second message before it reorders and
highlights for the first, even when a mention alert already fired (element-web#20859, S-Critical,
2022). Counts double on startup (element-web#25803). Undecryptable events count as notifications and
the count is never fixed after they decrypt (matrix-rust-sdk#5281, from element-x-android#4640).

**Root cause.** Counts are updated on sync arrival only. When an event decrypts later, nothing
recomputes. The rust SDK's only path that modified counts ran when processing the receipts extension
(matrix-rust-sdk#5281), fixed by moving count computation into the event cache (matrix-rust-sdk#6253).

**Triggers.** Keys arriving after events; backup restore; decryption retries.

**Affected.** element-web 2019 to 2023, matrix-rust-sdk 2025 to 2026.

**Evidence.**
https://github.com/element-hq/element-web/issues/20859,
https://github.com/element-hq/element-web/issues/25803,
https://github.com/matrix-org/matrix-rust-sdk/issues/5281,
https://github.com/matrix-org/matrix-rust-sdk/pull/6253,
https://github.com/element-hq/element-x-android/issues/4640

**Classification.** ARCHITECTURAL. Derived-state invalidation.

**Invariant.** Counts are recomputed whenever any input changes: a new event, a decryption result, a
receipt, a redaction, a membership change or a push rule change. Undecryptable events count as unread
(they may be messages) but not as notifications or highlights until decrypted and evaluated.

**Regression test [fault injection].** The proxy delays nio's room key to-device message. nio sends an
encrypted mention. Assert unread 1, highlight 0 before the key, and unread 1, highlight 1 within one
sync after the key arrives.

---

### U8. Several aggregation engines produce contradictory badges

**Symptom.** Home shows a badge no space admits to, or a space shows unread that Home does not;
clicking the Home badge does nothing (element-web#20372, 2021, fixed 2026). The people metaspace count
does not update (element-web#25679). Favourites shows 9 with no unread room in it (element-web#26945,
#24474). The favicon disagrees with room highlights (element-web#3060, 2017). The taskbar count
vanishes (element-web#19534); the macOS Dock badge stays clean for ordinary unread messages
(element-web#35041, 2026). Tab badges do not update (element-ios#5421); the launcher badge is always 3
on some devices (riot-android#3068).

**Root cause.** Element Web had two unrelated engines: the Home badge read a summary recomputed only
when a sync response landed, the space badges re-aggregated within 100 ms of a receipt or decryption,
and they also disagreed on low-priority rooms (element-web#34664, 2026). Its notification state
equality check compared mismatched serialised objects, so it fired on every recomputation
(element-web#34680).

**Fabric-specific hazard (verify on macOS 27).** The Dock badge belongs to Fabric.app. A UI-less agent
bundle cannot set Fabric.app's `NSDockTile`, and a `badge` on the agent's own notifications applies to
the agent's bundle. Decide how the badge is maintained while only the agent runs (for example, the app
recomputes from the store at launch, and the agent does not try).

**Evidence.**
https://github.com/element-hq/element-web/issues/20372,
https://github.com/element-hq/element-web/pull/34664,
https://github.com/element-hq/element-web/pull/34680,
https://github.com/element-hq/element-web/issues/25679,
https://github.com/element-hq/element-web/issues/26945,
https://github.com/element-hq/element-web/issues/3060,
https://github.com/element-hq/element-web/issues/35041,
https://github.com/element-hq/element-ios/issues/5421

**Classification.** ARCHITECTURAL. One derived-state pipeline.

**Invariant.** All aggregates (space, Home, favourites, Dock badge, menu bar) are computed from one
snapshot of per-room states, produced in the same transaction as the per-room states. Each aggregate
has a written formula (for example, Dock badge = number of rooms with a notification or highlight
count above zero), and the formulas are tested as properties.

**Regression test.** Property test over random room states and space memberships: after each applied
sync, assert Home with "all rooms" is at least the union of its spaces, every non-zero aggregate has a
room that explains it, and the Dock badge equals its formula. Integration: nio makes activity in rooms
across two spaces; assert every aggregate agrees after each sync.

---

### U9. Receipts lost, rejected or sent wrongly

**Symptom.** Rooms read while offline stay unread forever (matrix-rust-sdk#5115). Rooms are not marked
read after an update, even with "mark as read" (element-web#29813, 2025; riot-android#1459, 2017).
Rooms stay unread after sending a message, then go read, then unread again (element-x-ios#2375).
Receipts are disabled in settings but others still see them (element-desktop#2678, 2025). Receipts on
edits of threaded events are rejected (matrix-rust-sdk#6322). Duplicate receipts are sent
(matrix-rust-sdk#3133). Receipts sent while the user was not looking (see notifications N5).

**Root cause.** Receipts are sent as fire-and-forget calls from UI code. A failure (offline, server
rejects the thread) leaves local and server state diverged. The setting for public or private
receipts is applied in some code paths and not others. When the user's own message is the latest
event, a receipt request is a no-op, so the server never recomputes its counts
(matrix-rust-sdk#6837).

**Triggers.** Offline reading; quitting before the request completes; threads; multiple devices with
different settings.

**Affected.** riot-android 2017, element-x-ios 2024, element-web 2025, element-desktop 2025,
matrix-rust-sdk 2024 to 2026.

**Evidence.**
https://github.com/matrix-org/matrix-rust-sdk/issues/5115,
https://github.com/element-hq/element-web/issues/29813,
https://github.com/element-hq/riot-android/issues/1459,
https://github.com/element-hq/element-x-ios/issues/2375,
https://github.com/element-hq/element-desktop/issues/2678,
https://github.com/matrix-org/matrix-rust-sdk/pull/6322,
https://github.com/matrix-org/matrix-rust-sdk/pull/6837

**Classification.** ARCHITECTURAL. Needs a durable outbox with local echo.

**Invariant.** Receipts and read markers go through a durable outbox keyed by (room, thread, type),
coalesced to the newest position, applied locally at once (local echo), retried until the server
accepts or definitively rejects them, and flushed by whichever process owns sync. The receipt type is
taken from the user's setting at the moment the user read. A receipt behind the current effective
position is never sent.

**Regression test [fault injection].** Block the network. Read three rooms in the app. Quit. Restore
the network with only the agent running. Assert the server receives three receipts of the configured
type, each once, and that a second nio session as Fabric's user sees the rooms as read.

---

### U10. Read marker and receipt confusion; markers jump or vanish

**Symptom.** The read marker self-clears without user activity (element-web#938, 2016) or almost
instantly (element-web#23389). Jump-to-first-unread fails or throws (element-web#1146 2016, #20927).
Jumping to the first unread made recent history disappear from the timeline (element-web#31644, 2026).
Own read marker not updated when reading (element-x-ios#4173, element-x-android#2281).

**Root cause.** `m.fully_read` and `m.read` are separate positions with different meanings, and
clients mixed them or moved them on render events.

**Evidence.**
https://github.com/element-hq/element-web/issues/938,
https://github.com/element-hq/element-web/issues/23389,
https://github.com/element-hq/element-web/issues/1146,
https://github.com/element-hq/element-web/issues/31644,
https://github.com/element-hq/element-x-ios/issues/4173,
https://github.com/matrix-org/matrix-rust-sdk/pull/1233

**Classification.** Local.

**Invariant.** `m.fully_read` advances only when the user has scrolled past the marker while active,
never moves backwards, and is independent of receipts. Jumping to it never discards the live end of
the timeline.

**Regression test.** Open a room with 50 unread; scroll halfway; assert `m.fully_read` is at the last
seen event and receipts follow N5's gate. Restart; assert the marker is restored.

---

### U11. Room lifecycle (upgrades, leaves, ignored users) leaves phantom counts

**Symptom.** "Unread notification in a prior version of this room" (element-web#15312). An upgraded
room carries its predecessor's highlights with no way to clear them (element-web#34681, 2026). Rejected
invites keep counting (synapse#16954). Invites from ignored users keep a badge forever
(synapse#19909). Room upgrades lose notification settings (element-x-android#5797).

**Evidence.**
https://github.com/element-hq/element-web/issues/15312,
https://github.com/element-hq/element-web/pull/34681,
https://github.com/element-hq/synapse/pull/16954,
https://github.com/element-hq/synapse/issues/19909,
https://github.com/element-hq/element-x-android/issues/5797

**Classification.** Local, given U1's local computation.

**Invariant.** Counts exclude rooms the user has left, invites from ignored users, and rooms Fabric
does not show. If a predecessor's highlights are folded into a successor, marking the successor read
also clears the predecessor (receipt if still joined, local clear otherwise). Per-room notification
settings carry over on upgrade.

**Regression test.** nio invites Fabric's user from an account Fabric's user has ignored; assert no
badge. nio upgrades a room with an unread mention in the old version; Fabric marks the new room read;
assert all counts zero and the custom room notification setting copied.

---

### U12. Receipt and unread processing is slow and floods the UI

**Symptom.** Read receipt processing "dramatically slows down UI" on iOS (element-ios#1899, 2018).
Room list reordering lags (element-web#8184). Notification states emitted an update on every
recomputation, fanning out to room tiles, space badges and global state (element-web#34680, 2026).
Applying receipt updates was slow enough to need a fix (matrix-rust-sdk#4612) and parallel processing
(matrix-rust-sdk#5620). Synapse's badge query needed a rewrite and then a revert (synapse#16756,
#16979; synapse#13846).

**Root cause.** Receipts were processed on the main thread, for every member and every event, and
derived state was republished whether or not it changed.

**Evidence.**
https://github.com/element-hq/element-ios/issues/1899,
https://github.com/element-hq/element-web/issues/8184,
https://github.com/element-hq/element-web/pull/34680,
https://github.com/matrix-org/matrix-rust-sdk/pull/4612,
https://github.com/matrix-org/matrix-rust-sdk/pull/5620,
https://github.com/element-hq/synapse/issues/13846

**Classification.** ARCHITECTURAL. Incremental derived state off the main actor.

**Invariant.** Receipt ingestion and count derivation run off the main actor, cost O(changes in the
batch), and publish to the UI only when a derived value changes. Other users' receipts are stored
compactly (latest per user per thread) and only resolved for visible rows.

**Regression test.** In a room with 2,000 members, have nio bots send 10,000 receipts per minute.
Assert main-thread time attributable to receipts stays under a budget (signposted interval), and that
the UI publisher fires only for rooms whose counts changed.

---

### U13. Manual "mark as unread" flag conflicts with computed unread

**Symptom.** The "marked unread" dot appears on rooms that are simply unread, replacing the normal
indicator (element-ios#7350). Long-requested feature (element-meta#347, 123 upvotes) that, once built,
needed rules about when the flag clears (matrix-rust-sdk#5055: unset it when sending an unthreaded
receipt).

**Evidence.**
https://github.com/element-hq/element-ios/issues/7350,
https://github.com/matrix-org/matrix-rust-sdk/pull/5055,
https://github.com/matrix-org/matrix-rust-sdk/pull/5034

**Classification.** Local.

**Invariant.** The `m.marked_unread` flag is stored separately from computed unread, shown only when
set, and cleared whenever the user (on any device) sends an unthreaded receipt in the room.

**Regression test.** Mark a room unread in Fabric; assert account data written and dot shown. A second
nio session as Fabric's user reads the room; assert the flag clears.

---

## What this means for Fabric's design

1. Counts and badges are computed locally from stored facts. Server counts are hints at most, and
   never for encrypted rooms. (U1, U7)
2. The timeline store keeps a persisted order key per event, gap markers and a thread assignment per
   event. Receipts resolve against that order. (U2, U3, U6)
3. One definition of "counts as unread" and one push rule evaluator serve the room list, counts,
   notifications and receipts. (U4)
4. Sync responses commit atomically with their token; derived state is recomputable and recomputed on
   every input change. (U5, U7)
5. Receipts go through a durable outbox with local echo, behind the attention gate. (U9, and
   notifications N5)
6. All aggregates come from one snapshot. Decide early how the Dock badge is kept right while only the
   agent runs. (U8)
7. Make the read-receipt scenario suite deterministic by asserting on derived state after each applied
   batch, not on timing. Element's version of this suite is its flakiest.
