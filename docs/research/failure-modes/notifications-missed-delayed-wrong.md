# Failure modes: missed, delayed, empty, duplicate and wrong notifications

Domain: notifications-missed-delayed-wrong. Group: notifications. Researched 2026-10-02 against the
harvested corpus of 21 Element/Matrix repositories.

This is the owner's biggest pain point, so this report goes deeper than the others. Every mode below
ends with a design invariant Fabric must hold and a regression test that runs against tuwunel with
matrix-nio/vodozemac peers. Tests that need a killed process, a dropped or delayed connection, a
skewed clock or a mutated server response are marked **[fault injection]**. All tests assume
notifications go through a `NotificationSink` protocol that records `post(id, content, sound)` and
`withdraw(id)`, so a test sees exactly what would reach `UNUserNotificationCenter`.

## Overview

The digest matched 2,643 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1056 | element-desktop | 75 |
| element-android | 269 | element-meta | 41 |
| element-x-android | 245 | synapse | 38 |
| element-ios | 222 | matrix-react-sdk | 38 |
| element-x-ios | 161 | matrix-ios-sdk | 37 |
| riot-android | 151 | matrix-js-sdk | 35 |
| matrix-rust-sdk | 123 | vodozemac | 21 |
| sygnal | 98 | element-call / hydrogen-web / MAS | 18 / 13 / 2 |

By year: 2015=3, 2016=74, 2017=116, 2018=92, 2019=111, 2020=168, 2021=190, 2022=207, 2023=305,
2024=469, 2025=581, 2026=327 (to 2 October).

The element-web figure is inflated. The digest regex catches any "notif ... not" phrase, and the web
repo absorbed element-desktop, matrix-react-sdk and Jitsi traffic. Android (riot-android,
element-android, element-x-android: 665 items) and iOS (element-ios, element-x-ios, matrix-ios-sdk:
420) carry most of the real "I did not get notified" reports, because those clients depend on a
background process.

How it evolved:

- **2015 to 2017.** Web and riot-android evaluate push rules on live events. The first fixes are about
  not notifying for stale events at startup (matrix-react-sdk#53, 2015) and replays when browsing
  backlog (element-web#2608, 2016). riot-android sends message bodies through Google until the 2017
  and 2018 privacy fixes (riot-android#1047, #2051, #2059), then moves to `event_id_only` pushes plus a client fetch. Android Doze
  breaks background sync from 2016 (riot-android#609).
- **2018 to 2022.** "Sticky" notifications that come back (riot-android#2088), every message noisy
  (riot-android#2420), the RiotX rewrite losing read-elsewhere dismissal (element-android#523), iOS
  NSE out-of-memory in big rooms (element-ios#3868), the element-android notification drawer rewrite
  to stop duplicates (#4235), F-Droid needing a foreground service (#4298), Google Play pushes skipped
  by a wrong "already read" heuristic (#5132), a background worker latched in failure (#6837), and
  receipts sent from a backgrounded screen dismissing notifications (#7643).
- **2023 to 2024.** Element X starts from scratch and repeats most of it: NSE leaks (element-x-ios#1243,
  #1923), client-side push rule evaluation over sliding sync missing rooms (element-x-ios#1172),
  invites without notifications, mentions in encrypted rooms never pushed (element-x-android#775),
  badges driven by server counts (element-x-ios#2066), and notifications that persist after reading
  elsewhere (element-x-android#1998, 84 upvotes).
- **2025 to 2026.** Generic "You have new messages" fallbacks (element-x-android#5690), Android 15
  background network limits (element-x-android#6209), Element Call ringing that arrives late or never
  (element-x-android#4390), servers with non-spec default push rules making everything silent
  (element-x-ios#5132), Synapse badge bugs finally root-caused (synapse#19785, #20237, #20238), and
  Element X starting to count badges locally (element-x-ios#6187, September 2026).

The same failures recur in every generation of client. A rewrite resets the code but not the
architecture, so the bugs come back. That is the strongest signal in this domain.

## Failure modes, ordered by severity times frequency

| # | Mode | Severity | Architectural |
|---|---|---|---|
| N1 | Notifications driven by transient triggers, not derived from synced state | critical | yes |
| N2 | Background sync stops or latches with no recovery and no signal | critical | yes |
| N3 | Two processes share sync and crypto: wedged sessions, lost keys, token races | critical | yes |
| N4 | Notifications not withdrawn when read on another device | major | yes |
| N5 | Receipts sent when the user did not see the message | critical | yes |
| N6 | Encrypted rooms: push rules evaluated by a server that cannot read the event | critical | yes |
| N7 | Late room keys produce empty, generic or missing notifications | major | yes |
| N8 | Re-notifying for old or already-read events | major | yes |
| N9 | Duplicate notifications from two pipelines or processes | major | yes |
| N10 | Non-timeline triggers (invites, upgrades) never notify; EDUs do | major | yes |
| N11 | Push rule evaluation diverges from the spec and from the server | major | partly |
| N12 | Wrong sound: noisy for everything, or silent for mentions | major | no |
| N13 | Sleep and catch-up: floods, sound storms, no catch-up, or stale notifications | major | yes |
| N14 | Background process memory and CPU scale with account size | major | partly |
| N15 | Notifications silently disabled by settings, migrations or permissions | major | partly |
| N16 | Redactions and edits not reflected in posted notifications | major | no |
| N17 | Notification click opens the wrong place or a stale timeline | minor | partly |
| N18 | Notification shown for the room being read, or hidden when it should not be | minor | no |
| N19 | Thread notifications misrouted or double | minor | no |
| N20 | Remote push registration drift (relevant once APNs is added) | major | no |

---

### N1. Notifications driven by transient triggers, not derived from synced state

**Symptom.** Messages arrive and nothing is shown, or only some are shown. "Received 10 messages,
got 2 notifications" (element-x-ios#1923). "Phone switched off, switched on, no notification for what
arrived meanwhile" (riot-android#2266, 67 comments). "Most of my contacts never receive notifications"
(riot-android#2800).

**Root cause.** Each client treats a single external trigger (an FCM/APNs/UnifiedPush message, a
WorkManager job, an NSE invocation) as the unit of work: receive trigger, fetch one event, show one
notification. If the trigger is dropped, coalesced, delayed or the process dies before it finishes,
the notification is gone for good, because nothing later re-derives what should have been shown.
APNs delivers only one notification when the device has been offline (element-x-ios#5055). Sygnal
answers 429 and Synapse drops the push (sygnal#222), queues back up and never recover
(sygnal#144), Synapse's pusher stops when it falls behind (synapse#7113) or ignores its own backoff
(synapse#18363). Android caps posted notifications per app and silently refuses more
(element-x-android#1052). Android 15 starts the push handler without network (element-x-android#6209).
The element-x-ios team's own proposed fix (element-x-ios#5055, 2026) is exactly the design this report
recommends: compute the set of notification event IDs locally, check which were delivered, deliver the
rest, ignore what the push itself said.

**Triggers.** Device or laptop asleep or off; network flapping; process killed mid-handling
(OOM, OS limit); push provider outage or rate limit; many messages arriving in a burst; OS cap on
visible notifications.

**Affected.** riot-android 2016 to 2019, element-android 2019 to 2023, element-ios 2019 to 2024,
element-x-ios and element-x-android 2023 to 2026, Sygnal and Synapse throughout.

**Fix history.** Patches on top each time: foreground service (element-android#4314), WorkManager
with network constraint and 3 retries (element-x-android#6209), notification-count limits, NSE memory
trimming. Element X iOS only proposed a ledger-based redesign in 2026. Recurring for ten years.

**Evidence.**
https://github.com/element-hq/riot-android/issues/2266,
https://github.com/element-hq/riot-android/issues/2800,
https://github.com/element-hq/element-x-ios/issues/1923,
https://github.com/element-hq/element-x-ios/issues/5055,
https://github.com/element-hq/sygnal/issues/222,
https://github.com/element-hq/sygnal/issues/144,
https://github.com/element-hq/synapse/issues/7113,
https://github.com/element-hq/synapse/pull/18363,
https://github.com/element-hq/element-x-android/issues/1052,
https://github.com/element-hq/element-x-android/issues/6209

**Classification.** ARCHITECTURAL. It decides where notification state lives and who computes it.

**Invariant.** The set of notifications that should be visible is a pure function of the persisted
store: live events after the notification baseline, the user's receipts, push rules, decryption
results and a durable delivered-ledger keyed by event ID. Whichever process owns sync recomputes the
pending set after every committed sync batch and once at startup. Wake-ups (timers, network changes,
future APNs pushes) only trigger the recomputation; they never carry the decision.

**Regression test [fault injection].** (a) nio sends 20 messages to Fabric's user in 4 rooms; kill -9
the agent after the batch commits but before the sink records the posts; restart the agent; assert the
sink records exactly 20 posts with event-derived identifiers. (b) Kill before the batch commits;
restart; assert 20 posts, none twice. (c) Block the agent's network for 10 minutes with the proxy,
send 20 messages, restore; assert all 20 are accounted for under the catch-up policy of N13.

---

### N2. Background sync stops or latches with no recovery and no signal

**Symptom.** Notifications stop for hours or days until the app is opened, the cache is cleared or
the phone is rebooted. The UI often claims everything is fine ("Listening for events",
riot-android#1591).

**Root cause.** Sync supervision is ad hoc. element-android's `SyncWorker` merged the previous run's
failure result into the next run's input, so one uncaught exception made every later run skip syncing
until "Clear cache" (element-android#6837). The `SyncThread` could stay in `PAUSE` after a regression,
so messages stopped arriving (element-android#6782, fix #6884). Element Web did not reconnect after
wake (element-web#23026) or its sync loop stopped silently (element-web#26608). A single invalid event
in a notification batch failed the whole batch (element-x-android#5137). APNs registration died
silently with nothing logged (element-x-ios#991). A secondary account stopped syncing when not
selected (element-x-android#7408).

**Triggers.** Uncaught exception in a background job; state persisted across runs; sleep and wake;
network change; a malformed event; multi-account.

**Affected.** riot-android 2017 to 2019, element-android 2022, element-web 2017 to 2023,
element-x-ios 2023, element-x-android 2025 to 2026.

**Fix history.** Local fixes per incident. None of the clients has a watchdog that tells the user
notifications are paused.

**Evidence.**
https://github.com/element-hq/element-android/pull/6837,
https://github.com/element-hq/element-android/issues/6782,
https://github.com/element-hq/element-android/pull/6884,
https://github.com/element-hq/element-web/issues/23026,
https://github.com/element-hq/element-web/issues/26608,
https://github.com/element-hq/element-x-android/pull/5137,
https://github.com/element-hq/element-x-ios/issues/991,
https://github.com/element-hq/riot-android/issues/1591,
https://github.com/element-hq/element-x-android/issues/7408

**Classification.** ARCHITECTURAL. It shapes the concurrency model and the agent's lifecycle.

**Invariant.** Sync ownership is an explicit state machine with total transitions. Every error leads
to retry with bounded exponential backoff (cap at most 60 s for transient errors). No failure state
is persisted across process restarts. A failure processing one event is isolated to that event. A
watchdog requires a successful sync response within 2x the long-poll timeout; if not, the owner posts
a single "Fabric can't reach your server, notifications are paused" notice, and withdraws it on
recovery.

**Regression test [fault injection].** Proxy returns 500, then connection resets, then 30 s stalls
for 10 minutes; nio sends 5 messages in that window; restore; assert the agent recovers within the
backoff cap, the 5 messages are notified, and the "paused" notice was posted once and withdrawn.
Separately, inject a malformed timeline event (wrong `content` type) into a batch with 3 good events;
assert 3 posts and a logged error.

---

### N3. Two processes share sync and crypto: wedged sessions, lost keys, token races

**Symptom.** Undecryptable messages in notifications and in the app, Olm sessions "wedged", messages
sent by the phone that nobody can decrypt, and spurious hard logouts that silently end all
notifications.

**Root cause.** Element X iOS and Element iOS run the main app and the NSE against one store. The
crypto layer cached Olm sessions in memory; when the NSE advanced a ratchet, the app kept using its
stale copy and wedged the session (matrix-rust-sdk#3110, fixed by clearing the session cache on lock
acquisition in #3338 and tested by a cross-process race test #3343; element-ios#7790 and
matrix-ios-sdk#1854 for the older stack). The NSE answered key requests and encrypted events, moving
ratchets from a process that should only read (element-ios#7751); the share extension did the same
and broke rooms with duplicate message indexes (element-ios#7499). Two sync loops fought over
to-device events, which the server delivers once (matrix-rust-sdk#1928, "The Two Sync Loops").
OAuth refresh tokens rotate on use: the app and the NSE refreshed concurrently and one got
`invalid_grant`, logging the user out (element-x-android#3028, matrix-rust-sdk#2440 cross-process
refresh lock, matrix-rust-sdk#6794 still open in July 2026 for the case where the app is suspended
mid-refresh). MAS made refresh idempotent because a lost response also logged users out
(matrix-authentication-service#2795).

**Triggers.** Handover between processes while to-device traffic is in flight; a process suspended
(SIGSTOP-like) while holding state; key requests arriving in the background; token expiry near a
handover.

**Affected.** element-ios 2023 to 2024, element-x-ios 2023 to 2026, element-x-android 2024,
matrix-rust-sdk 2023 to 2026.

**Fix history.** Locks and cache invalidation added after the damage was seen in the field. The
logout race reopened in 2026. This is exactly Fabric's app plus agent design, so Fabric inherits all
of it unless the lease design covers it.

**Evidence.**
https://github.com/matrix-org/matrix-rust-sdk/issues/3110,
https://github.com/matrix-org/matrix-rust-sdk/pull/3338,
https://github.com/matrix-org/matrix-rust-sdk/pull/3343,
https://github.com/matrix-org/matrix-rust-sdk/issues/1928,
https://github.com/element-hq/element-ios/issues/7751,
https://github.com/element-hq/element-ios/issues/7499,
https://github.com/matrix-org/matrix-ios-sdk/pull/1854,
https://github.com/element-hq/element-x-android/issues/3028,
https://github.com/matrix-org/matrix-rust-sdk/issues/6794,
https://github.com/element-hq/matrix-authentication-service/issues/2795

**Classification.** ARCHITECTURAL. Process model, persistence and crypto state machine.

**Invariant.** Exactly one process holds the sync lease. The lease carries a monotonically
increasing fencing token, and every write to the crypto store, the sync token, the delivered-ledger
or the credentials checks the token inside the same SQLite transaction. On acquiring the lease, a
process drops every in-memory cache of Olm/Megolm sessions, device lists, push rules and credentials
and reloads them from the store. The non-owner never sends to-device messages, never encrypts, never
answers key requests and never refreshes tokens. A refreshed token pair is committed before the old
one is discarded, and a refresh that fails with `invalid_grant` first re-reads the store before
declaring logout.

**Regression test [fault injection].** Run app and agent concurrently; force a lease handover every
3 s for 5 minutes while a nio peer (with vodozemac) sends Olm to-device messages, Megolm messages and
key requests to Fabric's device. Assert: zero undecryptable events, no new Olm session created
because of "missing one-time key" or bad MAC, each message posted once. Second test: SIGSTOP the owner
while a token refresh is in flight (proxy holds the response), let the lease expire, let the other
process refresh, SIGCONT the first; assert the first fails its fenced commit, reloads, and the session
stays logged in.

---

### N4. Notifications not withdrawn when read on another device

**Symptom.** A notification stays in the notification centre after the user read the message on
another client, sometimes for days. Users then distrust every notification and start ignoring them.

**Root cause.** Notifications are fire-and-forget. Nothing links a posted notification to the user's
read state, so a receipt from another device has no path to the posted item. Element Android classic
cleared them only as a side effect of a full v2 sync triggered by the next push. Element X's
notification client uses a narrow sliding sync that never sees receipts for other rooms, so the side
effect disappeared; the maintainers say a dedicated sync extension is needed
(element-x-android#1998 root-cause comment). The only server signal is Synapse's badge-only push, and
the native sliding sync path does not give it (element-x-android#6121).

**Triggers.** Reading on desktop while the phone is asleep; reading on web while the background
process is not syncing; native sliding sync.

**Affected and recurrence.** riot-android 2016 (#94, #164, #526), RiotX 2019 (element-android#523,
regressed by the rewrite), element-android 2022 (#4862, 30 comments), element-x-android 2023
(#1998, 84 upvotes, open), element-x-ios 2024 (#2507), element-x-android 2026 (#6417). Both Element X
apps opened "Clear system notifications when room is fully read" tasks on 2026-10-01 (#7829, #6247).
Ten years, four codebases.

**Evidence.**
https://github.com/element-hq/riot-android/issues/164,
https://github.com/element-hq/riot-android/issues/526,
https://github.com/element-hq/element-android/issues/523,
https://github.com/element-hq/element-android/issues/4862,
https://github.com/element-hq/element-x-android/issues/1998,
https://github.com/element-hq/element-x-ios/issues/2507,
https://github.com/element-hq/element-x-android/issues/6417,
https://github.com/element-hq/element-x-android/issues/6121,
https://github.com/element-hq/element-x-android/issues/7829

**Classification.** ARCHITECTURAL. Notifications must be a projection of read state, maintained by
whichever process syncs.

**Fabric-specific hazard (verify on macOS 27).** `UNUserNotificationCenter` is per bundle. If the
agent bundle posts a notification, the main app's notification centre cannot remove it, and the
reverse. A design where the app owns sync but the agent posted earlier notifications will leave stuck
notifications forever unless withdrawals are routed to the bundle that posted them. One clean answer
is to make a single bundle the only poster at all times and have the sync owner send it post and
withdraw commands. The same per-bundle split applies to notification permission and Focus settings
(see N15).

**Invariant.** Each posted notification is recorded in the store with (room, thread, event ID, stream
order, posting bundle). Whenever the user's own `m.read`, `m.read.private` or `m.fully_read` from any
device covers that event in that thread, or the room is marked read, the event is redacted, or the
user leaves the room, the notification is withdrawn by the bundle that posted it within one sync
batch.

**Regression test.** nio (Bob) sends a message; Fabric's agent posts it. A second nio client logged in
as Fabric's user sends an `m.read` receipt for that event. Assert the sink records `withdraw` within
one sync. Repeat with app-only, agent-only, and with a handover between post and receipt. Variants:
threaded receipt on a thread message; unthreaded receipt covering a thread message; `m.read.private`.

---

### N5. Receipts sent when the user did not see the message

**Symptom.** Notifications pop up and vanish a second later on every device. The sender sees "read"
although the recipient never looked. On desktop, a room left open on an idle laptop marks messages
read, so the user's phone never alerts.

**Root cause.** Read receipts are fired by the view layer: a timeline item becoming "visible" in a
list adapter, or mouse movement over the window. element-android kept the timeline adapter attached
while the activity was paused, so new events in the last-open room were "seen" and receipted in the
background (element-android#7643, 29 upvotes, 48 comments; fixed by detaching the adapter on pause in
#7734). Element Web sent receipts on an idle foreground window (element-web#408, 2015), when the cursor
rested over the window (#427, 2015), whenever a room was open (#8041, 2019), and when the mouse passed
over the region of a hidden Electron window (#32369, open). element-ios rooms auto-marked themselves
read in the room list (element-ios#5045).

**Triggers.** Last-opened room left open; window behind another app; screen locked; idle user; app
backgrounded but not destroyed.

**Affected.** element-web 2015 to 2026, element-ios 2021, element-android 2022 (regression introduced
by threaded receipt work).

**Evidence.**
https://github.com/element-hq/element-android/issues/7643,
https://github.com/element-hq/element-android/pull/7734,
https://github.com/element-hq/element-web/issues/408,
https://github.com/element-hq/element-web/issues/427,
https://github.com/element-hq/element-web/issues/8041,
https://github.com/element-hq/element-web/issues/32369,
https://github.com/element-hq/element-ios/issues/5045,
https://github.com/element-hq/riot-android/issues/2855

**Classification.** ARCHITECTURAL. Receipt sending has to be one gate fed by an explicit attention
model, not a side effect of rendering.

**Invariant.** Fabric sends `m.read`, `m.read.private` or `m.fully_read` only when all hold: the main
window is key and on screen, the session is unlocked, the user has had input within the last N
seconds, and the event's row has been at least 50% visible for at least 1 s. The agent never sends a
receipt it did not take from the user's outbox.

**Regression test.** Open a room in Fabric, then make another window key (or minimise). nio sends a
message. Assert no `/receipt` or `/read_markers` request reaches the proxy for 60 s and the sink records
a post. Make the window key and scroll; assert one receipt. Repeat with the screen locked (simulated
lock notification) and with the user idle.

---

### N6. Encrypted rooms: push rules evaluated by a server that cannot read the event

**Symptom.** With "mentions and keywords" for group chats, mentions in encrypted rooms never notify
(element-x-android#775, element-x-ios#2411, "your homeserver does not support this option in
encrypted rooms", element-x-ios#3811). Or the opposite: notifications for every encrypted message
despite settings (element-web#2351, 2016), and "encrypted messages in group chats" settings that do
nothing (element-web#22568).

**Root cause.** The server evaluates push rules on `m.room.encrypted`. It cannot see mentions or
keywords, so it either pushes every encrypted event (`.m.rule.encrypted` notify) or none
(`dont_notify`, which is what "mentions only" sets). The fix needed a server change, MSC4028, which
pushes every encrypted event for the client to decide (element-x-android#7557, 2026: mentions silent
on matrix.org because the rule was absent). Client-side evaluation also needs a full push context:
the Element X notification client did not request `m.room.create`, so power levels could not be
computed and `@room` and call-notify rules filtered events out (matrix-rust-sdk#5486). Sliding sync
had never seen some rooms, so evaluation failed (element-x-ios#1172).

**Triggers.** Any encrypted group room with non-default settings; keywords; `@room`; rooms the
notification process has not loaded.

**Affected.** element-web 2016 to 2022, element-x-ios and element-x-android 2023 to 2026.

**Evidence.**
https://github.com/element-hq/element-x-android/issues/775,
https://github.com/element-hq/element-x-ios/issues/2411,
https://github.com/element-hq/element-x-ios/issues/3811,
https://github.com/element-hq/element-x-android/issues/7557,
https://github.com/matrix-org/matrix-rust-sdk/pull/5486,
https://github.com/element-hq/element-x-ios/issues/1172,
https://github.com/element-hq/element-web/issues/22568,
https://github.com/element-hq/element-web/issues/2351

**Classification.** ARCHITECTURAL. Fabric's agent already syncs everything, so it can do this
properly, but only if evaluation happens after decryption with a complete context.

**Invariant.** For every event in an encrypted room, Fabric evaluates push rules on the decrypted
cleartext event, with member count, own display name and user ID, sender power level, room power
levels and room version available from the local store. Server push decisions and
`unread_notifications` are never used for encrypted rooms. If the context is incomplete (for example
power levels unknown), Fabric fetches it before evaluating instead of defaulting to "no match".

**Regression test.** Set Fabric's account to mentions-and-keywords for group chats the way Element
does (disable notify on `.m.rule.message` and `.m.rule.encrypted`). In an encrypted room with nio as
moderator and a second nio as plain member, send: a plain message, an intentional mention
(`m.mentions`), a keyword hit, `@room` from the moderator, `@room` from the plain member. Assert posts
for mention, keyword and moderator `@room` only. Run once with tuwunel's own default rules and once
after explicitly setting spec defaults.

---

### N7. Late room keys produce empty, generic or missing notifications

**Symptom.** "** Unable to decrypt **" in a notification (element-web#6284, 2018), "X sent a message"
(element-ios#3295, 2020), blank notifications (element-ios#5274, 75% of notifications for one user),
"message" only (element-x-android#1178), the generic "You have new messages"
(element-x-android#5690, #5647), or nothing at all when the sender rotated the session
(element-x-ios#3898). A late key also costs incoming call rings (element-x-android#4390).

**Root cause.** Decryption is attempted once, when the push arrives. The Megolm key travels as a
to-device message that may arrive in a later sync, from backup, or after a key request. Clients post
whatever they have at that moment (a fallback or nothing) and never revisit. The rust SDK's
notification client ran exactly two encryption-sync iterations then gave up, and if the key came in
the first iteration it still waited a full poll timeout (matrix-rust-sdk#6982, 2026). Element X
Android collapsed UTD fallbacks into one notification to limit noise (element-x-android#1666), which
hides how often it happens. Transient network errors while resolving an event also produce the
fallback (element-x-android#5647).

**Triggers.** First message after the sender's session rotates (`/discardsession`, new device, member
change); to-device backlog; sender offline after sending; slow network in background.

**Affected.** element-web 2018, element-ios 2020 to 2021, element-x-android 2023 to 2026,
element-x-ios 2025.

**Evidence.**
https://github.com/element-hq/element-web/issues/6284,
https://github.com/element-hq/element-ios/issues/3295,
https://github.com/element-hq/element-ios/issues/5274,
https://github.com/element-hq/element-x-android/issues/1178,
https://github.com/element-hq/element-x-android/issues/5690,
https://github.com/element-hq/element-x-android/issues/5647,
https://github.com/element-hq/element-x-ios/issues/3898,
https://github.com/matrix-org/matrix-rust-sdk/pull/6982,
https://github.com/element-hq/element-x-android/pull/1666

**Classification.** ARCHITECTURAL. Needs a pending-decryption set that the notification pipeline
re-evaluates when keys arrive, in the same store both processes use.

**Invariant.** A live encrypted event that cannot be decrypted is kept in a pending set with its
arrival position. When a matching room key arrives (to-device, forwarded key, backup), Fabric
decrypts, evaluates push rules and, if the event is still unread and inside the catch-up window, posts
the notification. If Fabric posted a placeholder earlier, it replaces it in place using the same
identifier. The placeholder text never says "unable to decrypt"; it names the sender and room.
Network errors while resolving an event cause a retry, not a fallback.

**Regression test [fault injection].** The proxy holds nio's `/sendToDevice` carrying the room key for
20 s while nio's Megolm message reaches Fabric. Assert either no post or a placeholder post, then,
after release, exactly one post (or one in-place replacement with the same identifier) with the
decrypted body. Variant: key arrives after 2 hours of simulated time (outside the window), assert the
event counts as unread but posts nothing.

---

### N8. Re-notifying for old or already-read events

**Symptom.** Notifications for messages read long ago: on page refresh (element-web#3251, 2017), on
app restart (element-web#26584, 50 notifications), on a spare computer started after weeks
(element-web#26649), every time a room is opened in a fresh session (element-web#29981, a month-old
mention), on resume from sleep (element-web#11782), when browsing backlog (element-web#2608, 2016),
and as repeated buzzing every few minutes (element-android#6260, Z-Chronic; element-x-android#609,
#6253).

**Root cause.** "Is this event live?" is inferred from which code path produced it, not recorded. The
js-sdk marked events fetched for relation recursion as live and notified for them (matrix-js-sdk#3946,
2023). The Seshat indexer decrypted old events and the decryption listener added push actions and
badges (matrix-react-sdk#4414, 2020). Element Android re-posted notifications for events it had
already shown, re-triggering watches and automation (element-android#3657, 2021). Receipts arriving in
the same catch-up batch were applied after notifying. No client kept a durable record of what it had
already shown.

**Triggers.** Restart; refresh; cache clear; new session; back-pagination; search; indexer; relation
fetch; backup restore; resume from sleep.

**Affected.** element-web 2015 to 2025, element-android 2021 to 2023, element-x-android 2023 to 2026.

**Evidence.**
https://github.com/matrix-org/matrix-react-sdk/pull/53,
https://github.com/element-hq/element-web/issues/2608,
https://github.com/element-hq/element-web/issues/3251,
https://github.com/element-hq/element-web/issues/11782,
https://github.com/matrix-org/matrix-react-sdk/pull/4414,
https://github.com/element-hq/element-android/pull/3657,
https://github.com/matrix-org/matrix-js-sdk/pull/3946,
https://github.com/element-hq/element-web/issues/26584,
https://github.com/element-hq/element-web/issues/29981,
https://github.com/element-hq/element-x-android/issues/6253

**Classification.** ARCHITECTURAL. Requires a persisted notification baseline and delivered-ledger.

**Invariant.** Fabric only notifies for events whose live-sync stream position is after the account's
notification baseline (set at login, never reset by cache clears or migrations). Each candidate is
checked against the delivered-ledger by event ID before posting. Events obtained by pagination,
`/context`, `/event`, search, relation fetch or backup decryption never notify, with one exception:
a pending live event from N7 that finally decrypts.

**Regression test.** Post 5 notifications. Then restart the app, restart the agent, force a handover,
paginate the room's history to the beginning, restore room keys from backup, and clear the
timeline cache. Assert the sink records zero further posts.

---

### N9. Duplicate notifications from two pipelines or processes

**Symptom.** Two notifications per message (element-web#31215, open since 2023; #33108),
double sound (riot-android#2307), a silent and a noisy copy of the same message
(element-x-android#5384), copies multiplying while unread (element-x-android#6253), duplicates while
another client is active (element-x-ios#5714), double call notification (element-android#3400).

**Root cause.** More than one producer can post for the same event. element-android looped over
events and posted and cancelled as it went, racing the summary notification (fixed by a two-pass
"queue is the only source of truth, render the diff" design in element-android#4235, 2021). Element X
Android had duplicate UnifiedPush registrations ("more than one subscribed topic"), so one message
arrived twice through two endpoints (element-x-android#5690 thread). A grouped notification was
re-posted on every update. Element X Android had to stop repeating already-shown lines inside room
notifications (element-x-android#7370).

**Triggers.** Duplicate push registrations; push plus sync both delivering; two processes both
syncing during a handover; re-posting a group on update.

**Affected.** riot-android 2018, element-android 2021 to 2022, element-web 2023 to 2026,
element-x-android 2023 to 2026, element-x-ios 2026.

**Evidence.**
https://github.com/element-hq/element-web/issues/31215,
https://github.com/element-hq/element-android/pull/4235,
https://github.com/element-hq/element-android/issues/6260,
https://github.com/element-hq/riot-android/issues/2307,
https://github.com/element-hq/element-x-android/issues/5384,
https://github.com/element-hq/element-x-android/issues/6253,
https://github.com/element-hq/element-x-android/pull/7370,
https://github.com/element-hq/element-x-ios/issues/5714

**Classification.** ARCHITECTURAL. One writer to the OS notification centre.

**Invariant.** Exactly one component posts to the OS, using identifiers derived from (account, event
ID) for messages and (account, room, thread) for summaries. The delivered-ledger write commits before
the post; a crash between them causes at most a re-post with the same identifier, which replaces
rather than duplicates. The post is idempotent: posting an identifier already in the ledger does
nothing.

**Regression test [fault injection].** With app and agent both running, have the proxy delay sync
responses so a handover happens while 10 messages arrive. Assert the sink receives 10 distinct
identifiers, each posted once (a replacement with the same identifier is allowed and counted).

---

### N10. Non-timeline triggers (invites, upgrades) never notify; EDUs do

**Symptom.** "When I'm invited to a room: Noisy" does nothing (element-web#1649 2016, #2592 2016,
#1329 2016, #19109 2021, #31759 2026). Invites produce blank notifications and blank room previews
(element-x-ios#3256), cannot be accepted from the push (element-x-ios#1626, #4354, #4287). Element X's
SDK returned 403 when fetching invite notification details because the user is not in the room
(matrix-rust-sdk#2077). Room upgrades stop triggering notifications (element-web#11932). Meanwhile,
receipts with a `room_id` field from Conduit played notification sounds (element-web#17263).

**Root cause.** The notifier is attached to the UI's timeline event emitter. Invites arrive as
stripped state in `invite_state`, never as timeline events. When Element Web moved its listener from
the generic event stream to the timeline stream to stop EDUs from notifying (matrix-react-sdk#9664,
2022), it silently broke invite notifications for four years, until element-web#34665 (2026)
evaluated membership transitions after each sync. The rust SDK had no notification type for stripped
state until matrix-rust-sdk#2907 (2024).

**Triggers.** Invites (especially first invite from an unknown room), knocks, room upgrades, servers
that add extra fields to EDUs.

**Affected.** element-web 2016 to 2026, element-android 2020, element-ios 2021 to 2023,
matrix-rust-sdk 2023 to 2024, element-x-ios 2023 to 2025.

**Evidence.**
https://github.com/element-hq/element-web/issues/1649,
https://github.com/element-hq/element-web/issues/31759,
https://github.com/element-hq/element-web/pull/34665,
https://github.com/matrix-org/matrix-react-sdk/pull/9664,
https://github.com/element-hq/element-web/issues/17263,
https://github.com/matrix-org/matrix-rust-sdk/issues/1912,
https://github.com/matrix-org/matrix-rust-sdk/pull/2907,
https://github.com/matrix-org/matrix-rust-sdk/issues/2077,
https://github.com/element-hq/element-x-ios/issues/3256,
https://github.com/element-hq/element-web/issues/11932

**Classification.** ARCHITECTURAL. The evaluator belongs in the sync processor and must classify
every source in a sync delta.

**Invariant.** The notification evaluator consumes the normalised sync delta and explicitly handles
each source: timeline events of joined rooms, `invite_state` of invited rooms (notify once per
membership transition, using stripped state for names), knocks, and leaves (withdraw). Ephemeral
events and account data are never evaluated as notifications. Invite notifications never require a
server fetch the invitee is not allowed to make.

**Regression test.** nio invites Fabric's user to a new encrypted room (app closed, agent only). Assert
one post containing the inviter's display name and the room name taken from stripped state, with no
`/context` or `/rooms/.../event` call in the proxy log. Then a gappy sync carrying both the invite and
the join made on another device: assert no post. Send a receipt EDU with an extra `room_id` field via
the proxy: assert no post.

---

### N11. Push rule evaluation diverges from the spec and from the server

**Symptom.** Notifications missing or unexpected because the client evaluates rules differently from
the server or the spec.

**Root cause.** Several independent evaluators with subtle differences. js-sdk split condition keys on
every dot, so `content.m.relates_to.rel_type` never matched (matrix-js-sdk#1454, 2020; escaped dots
specified later in MSC3873, js-sdk#3134). A rule with no `pattern` threw inside sync and stopped
processing (matrix-js-sdk#1669). Client-side "default override rules" overruled what the server said
(matrix-js-sdk#2377), and merging them caused an infinite loop of PUTs to
`.m.rule.is_room_mention` (element-web#27173, js-sdk#4135). Continuwuity, a Conduit-family server like
tuwunel, ships predefined rules whose actions differ from the spec, so Element X decided every
notification was silent (element-x-ios#5132, fixed by normalising predefined actions in
matrix-rust-sdk#6296). Legacy rules being removed by MSC4210 broke settings code that expected them
(matrix-rust-sdk#5478). Element iOS's NSE used a stale copy of the push rules (element-ios#3720).
Override rules with empty actions take precedence over room rules, so disabling "contains display
name" by emptying its actions suppressed notifications in "all messages" rooms (synapse#19256).

**Triggers.** Unusual rule keys; malformed rules written by other clients or bots; non-Synapse
servers; rule changes on another device; spec rule-set changes.

**Affected.** riot-android 2016, js-sdk 2017 to 2024, element-ios 2020, rust SDK 2025 to 2026, all
servers.

**Evidence.**
https://github.com/matrix-org/matrix-js-sdk/issues/1454,
https://github.com/matrix-org/matrix-js-sdk/pull/1669,
https://github.com/matrix-org/matrix-js-sdk/issues/2377,
https://github.com/element-hq/element-web/issues/27173,
https://github.com/element-hq/element-x-ios/issues/5132,
https://github.com/matrix-org/matrix-rust-sdk/pull/6296,
https://github.com/matrix-org/matrix-rust-sdk/pull/5478,
https://github.com/element-hq/element-ios/issues/3720,
https://github.com/element-hq/synapse/issues/19256,
https://github.com/element-hq/riot-android/issues/804

**Classification.** Partly ARCHITECTURAL. A single evaluator used by both processes, and a settings
layer that only writes spec-defined changes.

**Invariant.** Push rule evaluation is one pure, total function shared by app and agent, tested
against the spec's examples. Unknown condition kinds do not match. A malformed rule is skipped and
logged, and never aborts processing of other rules or events. Rule IDs the server lacks are filled
from the spec defaults for Fabric's own evaluation; rules the server has are authoritative, except
that a predefined rule whose actions omit the spec sound tweak is reported to the user. Rule changes
in a sync batch are applied before evaluating that batch's events. Settings UI toggles rules with the
`enabled` flag or documented action sets, and never writes catch-all overrides.

**Regression test.** Table-driven unit tests over spec examples, including dotted and escaped keys.
Integration: fetch tuwunel's default ruleset at test start and diff it against the spec defaults
(report differences as test output, since a Conduit-family server already shipped divergent ones).
Use nio to PUT a rule with no `pattern`; assert Fabric keeps notifying for other events. Change a rule
from a second nio session in the same batch as a matching message; assert the new rule applies.

---

### N12. Wrong sound: noisy for everything, or silent for mentions

**Symptom.** After one mention, every message in the room plays a sound ("bing bing bing bing",
element-android#6167, S-Critical, open since 2022; element-x-android#3657, #3969; riot-android#2420,
2018). Or mentions arrive silently (element-x-android#7557), or all notifications are silent
(element-ios#7636; element-x-ios#5132; sygnal#107).

**Root cause.** The sound decision is made for the per-room group, not per event. Android re-posts the
room notification with the group's "noisy" flag whenever any event in it was noisy, so later quiet
events re-alert. Pushers in `event_id_only` format drop tweaks, so clients default either way
(matrix-rust-sdk#6277). Servers whose default rules omit sound tweaks make the SDK decide "silent".

**Triggers.** Busy rooms with one earlier mention; non-Synapse servers; push format choices.

**Affected.** riot-android 2018, element-android 2022 to 2026, element-ios 2023, element-x-android
2024 to 2026, element-x-ios 2026.

**Evidence.**
https://github.com/element-hq/element-android/issues/6167,
https://github.com/element-hq/riot-android/issues/2420,
https://github.com/element-hq/element-x-android/issues/3969,
https://github.com/element-hq/element-x-android/issues/7557,
https://github.com/element-hq/element-ios/issues/7636,
https://github.com/matrix-org/matrix-rust-sdk/pull/6277,
https://github.com/element-hq/sygnal/issues/107

**Classification.** Local, but it needs to be designed in from the start.

**Invariant.** The sound of a posted notification equals the `sound` tweak in the actions evaluated
for that event alone. Updating or replacing a grouped notification for a quiet event posts without
sound. At most one sound plays per sync batch (see N13).

**Regression test.** In a group room with default rules (notify, no sound), nio sends a mention, then
three plain messages. Assert the sink records sound only on the first post.

---

### N13. Sleep and catch-up: floods, sound storms, no catch-up, or stale notifications

**Symptom.** After waking a Mac, notification sounds stack into one loud blast (element-web#31996,
macOS Sequoia). Every notification replays even though they were read elsewhere (element-web#11782).
Messages missing until refresh after unsleeping (element-web#3375, 2017). Pushes for messages
already read on another client while offline (riot-android#94, 2016). No notification at all for what
arrived while the phone was off (riot-android#2266). Badges and mention lists wrong in the morning
because a gappy sync dropped events that were never evaluated (element-web#17223).

**Root cause.** Catch-up is processed event by event in arrival order, with receipts applied later in
the batch, and the timeline gap of a limited sync is treated as "nothing happened". Element Web's
throttle for sounds only arrived in 2026 (element-web#33989). The react-sdk maintainers wrote in 2020
that ideally they would "fill any gaps created by a limited sync and store them, and only from this
create e2ee notifications" (matrix-react-sdk#4414). Nobody did.

**Triggers.** Laptop lid closed overnight; long network outage; limited timelines; many rooms active.

**Affected.** riot-android 2016 to 2018, element-web 2016 to 2026.

**Evidence.**
https://github.com/element-hq/element-web/issues/31996,
https://github.com/element-hq/element-web/pull/33989,
https://github.com/element-hq/element-web/issues/11782,
https://github.com/element-hq/element-web/issues/3375,
https://github.com/element-hq/riot-android/issues/94,
https://github.com/element-hq/riot-android/issues/2266,
https://github.com/element-hq/element-web/issues/17223,
https://github.com/matrix-org/matrix-react-sdk/pull/4414

**Classification.** ARCHITECTURAL. Catch-up is a batch policy over the whole delta, and gaps must be
filled before evaluation.

**Invariant.** On resume the owner fetches the full delta. If a room's timeline is limited, it
back-paginates (bounded per room and in total) to the last processed position before evaluating.
Receipts, redactions and memberships in the delta are applied before evaluation. Nothing is posted for
events covered by the user's receipts. Per room, at most K individual notifications plus one summary
("12 more messages in #room"); at most one sound for the whole catch-up batch; nothing older than the
configured window (for example 24 h) is posted individually.

**Regression test [fault injection].** Block the agent's network. nio sends 200 messages across
5 rooms, including 2 mentions; a second nio session as Fabric's user reads room A. Restore the network
with tuwunel's sync timeline limit set low so rooms come back limited. Assert: no posts for room A;
both mentions posted; other rooms summarised within K; one sound in total; no event before the gap is
missing from the evaluation (checked against nio's sent list).

---

### N14. Background process memory and CPU scale with account size

**Symptom.** Missing notifications because the notification process is killed. The iOS NSE has
roughly 24 MB.

**Root cause.** Element iOS deserialised all state events of big rooms such as Matrix HQ in the NSE
and ran out of memory (element-ios#3868, 2020). Element X leaked 6 to 9 MB per push and crashed
(element-x-ios#1243, #1923, 2023). Creating the notification client loaded every `RoomInfo` from
storage, a 1.5 MB broadcast channel, 2 MB per CPU thread in the runtime and SQLite caches, all of
which had to be trimmed (matrix-rust-sdk#4801, #4766, #4787, 2025, for element-x-ios#3785 and #3898).

**Triggers.** Thousands of rooms; big rooms; many pushes in a row; leaks per invocation.

**Affected.** element-ios 2020, element-x-ios 2023 to 2025.

**Evidence.**
https://github.com/element-hq/element-ios/issues/3868,
https://github.com/element-hq/element-x-ios/issues/1243,
https://github.com/element-hq/element-x-ios/issues/1923,
https://github.com/matrix-org/matrix-rust-sdk/issues/4801,
https://github.com/matrix-org/matrix-rust-sdk/pull/4766,
https://github.com/matrix-org/matrix-rust-sdk/pull/4787,
https://github.com/element-hq/element-x-ios/issues/3785

**Classification.** Partly ARCHITECTURAL. macOS has no 24 MB cap, but the requirement says the agent
must be light, and the loading strategy is a data-model decision.

**Invariant.** The agent's resident memory is bounded and does not grow with the number of joined
rooms; it loads room state only for rooms present in the current delta, with lazy-loaded members.
Idle CPU is near zero: sync uses long-polling with a timeout of at least 30 s, and no timers fire more
often than once a minute while idle. Memory after 10,000 processed notifications equals memory after
100, within a small tolerance.

**Regression test.** Script tuwunel to create 2,000 rooms for Fabric's user. Run the agent alone,
send 10,000 messages over time from nio, sample agent RSS every minute; assert a fixed ceiling and no
upward trend. Sample CPU for 10 idle minutes; assert under 1% average and at most one request per
long-poll period.

---

### N15. Notifications silently disabled by settings, migrations or permissions

**Symptom.** Notifications stop after an update until the user toggles them off and on
(element-web#23456, 2022: wrong default for a new per-device setting). Push notifications disable
themselves (element-ios#2348, 2019). Migrating from the old app does not enable notifications
(element-android#1723, 2020). Turning notifications off on one device turns them off everywhere
(element-android#3526). A new client gets nothing until another client unsets the account-wide master
rule (element-x-android#5864).

**Root cause.** Device-level and account-level switches are conflated. "Disable on this device"
toggles `.m.rule.master`, which is global. New settings get the wrong default during migration.
Nothing tells the user that the effective state is "off".

**Fabric-specific hazard.** The agent is a separate bundle, so it probably needs its own notification
authorisation. If the user grants it to Fabric.app and denies or ignores the agent's prompt, the agent
posts into the void. Focus modes and "deliver quietly" also apply per bundle.

**Evidence.**
https://github.com/element-hq/element-web/issues/23456,
https://github.com/matrix-org/matrix-react-sdk/pull/9388,
https://github.com/element-hq/element-ios/issues/2348,
https://github.com/element-hq/element-android/issues/1723,
https://github.com/element-hq/element-android/issues/3526,
https://github.com/element-hq/element-x-android/issues/5864,
https://github.com/element-hq/riot-android/issues/1386

**Classification.** Partly ARCHITECTURAL (where settings live, and a single "effective notification
state" computed for each posting bundle).

**Invariant.** Fabric computes an effective notification state from: `.m.rule.master`, the per-device
setting stored locally (and mirrored to MSC3890 account data only as information), OS authorisation
for each posting bundle, and the agent's login-item registration. Whenever any of these makes the
effective state "off" or "degraded", the app shows a persistent banner naming the cause. Migrations
never change notification settings. Per-device switches never write global push rules.

**Regression test.** nio, logged in as Fabric's user, enables `.m.rule.master`. Assert Fabric shows
the banner and posts nothing for a new message. Mock the OS authorisation provider to "denied" for the
agent bundle only; assert the banner names the agent. Toggle Fabric's per-device switch; assert the
proxy sees no push rule write.

---

### N16. Redactions and edits not reflected in posted notifications

**Symptom.** A redacted image stays visible in the notification shade. During a CSAM attack on a
public room, the images remained in Element X's notifications hours after the attacker was banned and
redacted (element-x-android#3310). Redacted-before-delivery messages produce a fallback notification
(element-x-android#5569, fixed by #6241 in 2026). Deleted messages still show (element-x-android#5766,
#7023, #7151, 2026). Edited messages create recurring notifications (element-web#10314, 2019).
Redactions show up as notifications (element-android#723, 2019).

**Root cause.** Posted notifications are never updated; redactions are not part of the notification
lifecycle.

**Evidence.**
https://github.com/element-hq/element-x-android/issues/3310,
https://github.com/element-hq/element-x-android/issues/5569,
https://github.com/element-hq/element-x-android/pull/6241,
https://github.com/element-hq/element-x-android/issues/5766,
https://github.com/element-hq/element-x-android/issues/7151,
https://github.com/element-hq/element-web/issues/10314,
https://github.com/element-hq/element-android/issues/723

**Classification.** Local, provided N4's notification index exists.

**Invariant.** A redaction of a notified event withdraws its notification (or replaces it with
content-free text) within one sync. An event redacted before Fabric evaluates it never notifies. Edits
(`m.replace`) never create a new notification unless push rules say so (`.m.rule.suppress_edits` is
respected) and update an existing notification in place.

**Regression test.** nio sends an image, Fabric posts, nio redacts; assert withdraw. Block network,
nio sends and redacts, restore; assert no post. nio edits a notified message; assert no new post and
an in-place update with the same identifier.

---

### N17. Notification click opens the wrong place or a stale timeline

**Symptom.** Tapping a notification lands on the room list or the wrong room
(riot-android#1889, element-ios#2607, #3159, element-x-android#2778 when the app was not running), or
shows a stale timeline with no spinner (element-ios#4471) or a gap (element-ios#4788). The message just
shown in the notification is not in the timeline until a sync completes (element-x-ios#1284, #2742).

**Root cause.** The notification process and the app do not share the event: the app must sync again
to find it. Cold-launch deep links are handled before the app is ready.

**Evidence.**
https://github.com/element-hq/riot-android/issues/1889,
https://github.com/element-hq/element-ios/issues/2607,
https://github.com/element-hq/element-ios/issues/4471,
https://github.com/element-hq/element-x-android/issues/2778,
https://github.com/element-hq/element-x-ios/issues/1284,
https://github.com/element-hq/element-x-ios/issues/2742

**Classification.** Partly ARCHITECTURAL. Fabric's shared store solves the data half if the agent
writes the event before posting.

**Invariant.** The agent commits the event to the shared store before posting. Clicking a
notification opens Fabric at that event even on cold launch and with no network, rendering from the
store; the deep link is queued until the store is open.

**Regression test [fault injection].** Agent only; nio sends a message; agent posts. Block the
network. Invoke the notification response handler with the app not running. Assert the app opens the
room scrolled to that event, rendered from the local store.

---

### N18. Notification shown for the room being read, or hidden when it should not be

**Symptom.** Notifications for messages in the room currently on screen (riot-android#1336, 2017;
element-x-android#866, 2023). The opposite, notifications dismissed because the room was the last one
open although the app was in the background (element-android#7773).

**Root cause.** "Is the user looking at this room?" is approximated by "is this room's screen alive".

**Evidence.**
https://github.com/element-hq/riot-android/issues/1336,
https://github.com/element-hq/element-x-android/issues/866,
https://github.com/element-hq/element-x-android/pull/867,
https://github.com/element-hq/element-android/issues/7773

**Classification.** Local. Shares N5's attention model.

**Invariant.** Suppress a notification only if the main window is key, the room (and thread) is the
visible one, the timeline is scrolled to the bottom, and the user is active. Otherwise post.

**Regression test.** Room open and window key, scrolled to bottom: nio message, assert no post. Window
not key: assert post. Room open but scrolled up: assert post.

---

### N19. Thread notifications misrouted or double

**Symptom.** A notification for the thread root and another for the reply (element-web#24336).
Notifications for threads the user does not follow (element-meta#1045). Tapping a thread notification
opens the main timeline (element-android#7770), and quick replies go to the main timeline instead of
the thread (element-android#7475). A thread opened from a notification does not show the new message
(element-ios#6628).

**Evidence.**
https://github.com/element-hq/element-web/issues/24336,
https://github.com/element-hq/element-meta/issues/1045,
https://github.com/element-hq/element-android/issues/7770,
https://github.com/element-hq/element-android/issues/7475,
https://github.com/element-hq/element-ios/issues/6628

**Classification.** Local, given the thread assignment from the unread-counts report (U3).

**Invariant.** Notification identity and grouping include the thread. A quick reply from a thread
notification sends an `m.thread` relation. Thread subscription rules (MSC4306, if supported by the
server) are evaluated with the rest of the push rules.

**Regression test.** nio replies in a thread; assert one post grouped under the thread; send a quick
reply through the sink's reply action; assert the sent event has `rel_type: m.thread`.

---

### N20. Remote push registration drift (relevant once APNs is added)

**Symptom.** No pushes after logging out and in again (element-x-ios#2602), pushes still arriving
after logout or auth error with no content (element-x-ios#1619, element-x-android#790), pusher not
registered when the user picks the same distributor (element-android#6890), duplicate UnifiedPush
registrations (element-x-android#5690), a crash loop after changing the gateway
(element-x-android#5947), Firebase sender ID mismatch (sygnal#147).

**Classification.** Local. Fabric's agent does not need a pusher, but this list is the checklist for
the later APNs addition.

**Evidence.**
https://github.com/element-hq/element-x-ios/issues/2602,
https://github.com/element-hq/element-x-ios/issues/1619,
https://github.com/element-hq/element-android/pull/6890,
https://github.com/element-hq/element-x-android/issues/5947,
https://github.com/element-hq/sygnal/issues/147

**Invariant.** If APNs is added, the pusher set is reconciled at every launch (exactly one per
device, removed on logout, replaced on token change), and remote pushes only wake the N1 derivation.

**Regression test.** With a mock push gateway: login, logout, login; assert exactly one pusher for the
current device in `GET /pushers` and none for the old one.

---

## What this means for Fabric's design

1. Notifications are a projection of the store, maintained in the same transaction as each sync
   batch: a baseline position, a delivered-ledger, a pending-decryption set and a posted-notification
   index. Post and withdraw are both derived. (N1, N4, N7, N8, N9, N13, N16)
2. The lease must fence every write and force cache reloads on acquisition. Test handover under load
   from day one. (N3)
3. One bundle posts and withdraws, because macOS will not let one bundle remove another's
   notifications. Decide this before writing the agent. (N4, N9, N15)
4. Receipts go through one gate driven by an attention model. (N5, N18)
5. Push rules are evaluated locally on decrypted events, by one evaluator, with complete context.
   (N6, N11, N12)
6. Catch-up is a batch policy with gap filling, receipts first, coalescing and one sound. (N13)
7. Silence is never ambiguous: a watchdog and an effective-notification-state banner. (N2, N15)
