# Failure modes: VoIP calls and call ringing

Domain: voip-calls. Group: notifications. Researched 2026-10-02 against the harvested corpus of 21
Element/Matrix repositories.

The requirements list incoming calls among the things Fabric must notify about, from the app and from
the background agent. This report therefore weights ringing (the notification side of calls) above
media quality. Each mode ends with a design invariant and a regression test. Signalling tests use
matrix-nio sending `m.call.*` (and, where relevant, MatrixRTC) events against tuwunel. Tests that need
real media need a WebRTC peer that we did not write; `aiortc` (Python) would fit next to matrix-nio but
is not yet installed under `.tools/`. Tests that need a killed process, a dropped connection or a
skewed clock are marked **[fault injection]**.

Scope note. Spec VoIP (`m.call.invite`, `m.call.answer`, `m.call.select_answer`, `m.call.reject`,
`m.call.hangup`, `m.call.candidates`, `m.call.negotiate`) is in the stable spec. MatrixRTC (Element
Call: `m.call.member` / `m.rtc.member` state, `m.call.notify` / `m.rtc.notification`, delayed events,
LiveKit transport) is MSC-based. Element X users can only place Element Call calls, so Fabric needs at
least to ring for them if it wants to hear from Element X users at all.

## Overview

The digest matched 2,770 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 865 | matrix-ios-sdk | 59 |
| element-call | 394 | matrix-rust-sdk | 49 |
| element-android | 328 | element-desktop | 41 |
| element-ios | 316 | synapse | 38 |
| riot-android | 196 | element-meta | 27 |
| element-x-android | 119 | sygnal | 14 |
| element-x-ios | 105 | hydrogen-web | 12 |
| matrix-js-sdk | 101 | MAS / vodozemac / sydent | 4 / 2 / 1 |
| matrix-react-sdk | 99 | | |

By year: 2015=16, 2016=164, 2017=210, 2018=107, 2019=147, 2020=335, 2021=397, 2022=408, 2023=311,
2024=182, 2025=244, 2026=249.

The regex is noisy ("camera" and "microphone" catch voice messages and camera uploads), but the shape
is clear. Element Web's top item by signal is Jitsi screen sharing in Electron (element-web#32398, 85
upvotes, open since 2017), which says more about embedding a web conferencing widget than about Matrix
calls.

How it evolved:

- **2015 to 2016.** Legacy 1:1 calls in the web client. The incoming-call box only appears in the
  right room (element-web#19), switching rooms or hiding the left panel mutes the call
  (element-web#31, #621), answered calls still ring (element-web#344, js-sdk#54), calling someone who
  is calling you confuses everything (element-web#773, #1206), users without webcams cannot answer
  (element-web#188, #466).
- **2017 to 2019.** Jitsi widgets for group calls, TURN credentials not renewed (riot-android#1744),
  calls missed while offline ringing later (fixed for web in js-sdk#1083, 2019).
- **2020 to 2021.** VoIP v1 (MSC2746) rewrite in matrix-js-sdk: reject, select_answer, glare, hold,
  transfer, local age for ring decisions (js-sdk#1499). A burst of regressions follows: no ringing and
  broken call notifications after a listener refactor (js-sdk#1789, #1858), glare broken
  (element-web#18538), one-way media (element-web#17250).
- **2022 to 2023.** Element Call: full-mesh group calls with to-device signalling, then LiveKit SFU.
  Missing participants because of key changes (element-call#464), Olm bad MAC delaying connection
  (element-call#836), membership expiry and clock skew (js-sdk#2446, #3900).
- **2024 to 2026.** Element X rings through `m.call.notify` / `m.rtc.notification` delivered by push.
  Rings arrive late or never (element-x-android#4390, 19 upvotes, open), ringing does not stop
  (element-x-android#4604), delayed-event leaks cause reconnect loops (element-web#31573), and server
  configuration blocks calls entirely (synapse#19621).

As in the notification domain, every generation of client re-learns the same ringing lessons.

## Failure modes, ordered by severity times frequency

| # | Mode | Severity | Architectural |
|---|---|---|---|
| V1 | Incoming call ring missed or late | critical | yes |
| V2 | Ghost rings for calls that already ended | major | yes |
| V3 | Ringing does not stop when answered elsewhere or cancelled | major | yes |
| V4 | Call lifetime tied to UI components; duplicate sessions; wedged states | major | yes |
| V5 | Incoming call alert lives in a UI widget, not a system alert | major | yes |
| V6 | Glare and multi-device answer races | major | partly |
| V7 | Media capture lifecycle and permissions | major | partly |
| V8 | TURN and ICE configuration, credential expiry, misleading errors | major | no |
| V9 | MatrixRTC membership liveness, delayed events and media keys | major | yes |
| V10 | Calls keep the machine awake or the sync loop hot | minor | no |
| V11 | Signalling interop: versions, event type variants, call push rules | minor | no |

---

### V1. Incoming call ring missed or late

**Symptom.** The caller's other devices ring, the phone stays silent or rings minutes later
(element-x-android#4390, open). No ringing in DM rooms after an update (element-x-android#5113). A
generic notification instead of a ring (element-x-android#5659, #4802, #4720, element-x-ios#4356).
Incoming calls broken when the app is in the background (element-android#7690). No ring with a
self-hosted ntfy (element-android#8761, 73 comments). No ring for Jitsi group calls
(element-android#7761). iOS VoIP pushes significantly delayed (sygnal#323) or broken with a custom
Sygnal (element-ios#3857, 45 comments). The caller gives up after 30 s, before a sleepy phone even
starts ringing (element-x-android#5893).

**Root cause.** Several, all of the same kind: the ring depends on a fragile chain that is processed
like any other notification.
- Decryption: the call notify event in an encrypted DM could not be decrypted in time; retries never
  got the event, so the ring never started (element-x-android#4390 logs). Call events decrypted
  asynchronously were missed by handlers that only looked at the first emission (js-sdk#530, 2017;
  js-sdk#1698, 2021, where the handler waited for all decryptions and so processed nothing).
- Head-of-line blocking: a push for an `io.element.call.encryption_keys` event was fetched first and
  held up the `m.call.notify` fetch for 12 s, past the ring threshold (element-x-android#4390).
  Element X iOS cut its network timeout from 30 s to 15 s to stop event requests blocking each other
  (element-x-ios#4078).
- Missing context: the notification client did not request `m.room.create`, so power levels were
  unknown and `@room` and call-notify push rules filtered the event out (matrix-rust-sdk#5486, the root
  cause of element-x-android#5113).
- Batch failure: one invalid event in the notification batch dropped every notification in it,
  including the call (element-x-android#5137).
- OS limits: Android refused to start the call service from the background
  (`BackgroundServiceStartNotAllowedException`, element-android#7690).
- Push rules: the call notify event was filtered by push rules until special-cased
  (element-android#8945); the room call rule had to move from override to underride (js-sdk#3185).

**Triggers.** Encrypted DMs; new Megolm session for the call; several call-related events arriving
together; background or sleeping device; slow push gateways; strict time windows.

**Affected.** riot-android 2018, element-ios 2020 to 2021, element-android 2022 to 2024, element-x
2024 to 2026, Sygnal throughout.

**Evidence.**
https://github.com/element-hq/element-x-android/issues/4390,
https://github.com/element-hq/element-x-android/issues/5113,
https://github.com/matrix-org/matrix-rust-sdk/pull/5486,
https://github.com/element-hq/element-x-android/pull/5137,
https://github.com/element-hq/element-x-ios/pull/4078,
https://github.com/element-hq/element-android/issues/7690,
https://github.com/element-hq/element-android/issues/8761,
https://github.com/element-hq/element-ios/issues/3857,
https://github.com/element-hq/sygnal/issues/323,
https://github.com/element-hq/element-x-android/issues/5893,
https://github.com/matrix-org/matrix-js-sdk/pull/1698

**Classification.** ARCHITECTURAL. Call signalling needs its own priority path in the sync processor.

**Invariant.** Call-starting events (`m.call.invite`, `m.call.notify`, `m.rtc.notification`, and
MatrixRTC membership for a DM) are processed first in each sync batch, independently of other events,
with their full push context. If one is undecryptable, Fabric retries decryption until the call's
lifetime expires, and if the room is a DM it rings with "Incoming call from <sender>" anyway, since
the sender and room are known without decryption. A failure on any other event in the batch never
delays or drops the ring. Fabric rings for at least the event's declared lifetime (`lifetime` for
legacy invites, `lifetime` in the RTC notification), never a shorter local constant.

**Regression test [fault injection].** In an encrypted DM, nio sends 50 messages and then an
`m.call.invite` (and separately an `m.rtc.notification`), with the proxy holding the room key for 5 s
and one malformed event inserted in the same batch. Assert the sink records an incoming-call alert
within 6 s of the invite, before the 50 message notifications are processed, and that it lasts until
the invite lifetime unless answered.

---

### V2. Ghost rings for calls that already ended

**Symptom.** A "creepy ghost call" rings for a second when the phone comes back online, for a call
that was missed long ago; if the user is quick enough to pick up, a one-sided call is established and
recorded in both timelines (element-android#5917). Phantom incoming calls on startup or when opening a
room days later (element-web#21294, #22592). A rejected call rings again after refresh (fixed in
js-sdk#1562, 2020). Element X iOS drops genuine calls because it wrongly concludes the room "no longer
has an ongoing call" (element-x-ios#5075, 2026).

**Root cause.** Call events are processed one by one in arrival order. On catch-up, the invite is seen
before the hangup in the same batch and starts ringing. The web client fixed this on startup in 2015
(js-sdk#54: check answered, hung up and lifetime before emitting) but only extended it to calls that
happened while offline in 2019 (js-sdk#1083, "always process call events in batches"). Lifetime checks
used the local clock against `origin_server_ts` until js-sdk#1499 (2020) switched to a local age
derived from `unsigned.age`, and some servers omit `unsigned.age` on some events, which made events
look brand new forever (js-sdk#3900, 2023). Element X iOS replaced the time check with "does the room
info say a call is ongoing", and stale room info now discards real calls (element-x-ios#4078, #5075).

**Triggers.** Device offline during a call; app started after a call; opening a room that contains an
old call; clock skew; servers without `unsigned.age`; own-device rejects.

**Affected.** element-web 2015 to 2022, element-android 2022, element-x-ios 2025 to 2026.

**Evidence.**
https://github.com/element-hq/element-android/issues/5917,
https://github.com/element-hq/element-web/issues/21294,
https://github.com/element-hq/element-web/issues/22592,
https://github.com/element-hq/element-web/issues/344,
https://github.com/matrix-org/matrix-js-sdk/pull/54,
https://github.com/matrix-org/matrix-js-sdk/pull/1083,
https://github.com/matrix-org/matrix-js-sdk/pull/1499,
https://github.com/matrix-org/matrix-js-sdk/pull/1562,
https://github.com/matrix-org/matrix-js-sdk/pull/3900,
https://github.com/element-hq/element-x-ios/issues/5075

**Classification.** ARCHITECTURAL. Call state is a reduction over the whole batch, with server-relative
time.

**Invariant.** The ring decision is made after applying the entire sync batch and after decryption of
the call's events. Fabric rings only if no answer, reject, select_answer or hangup for that call exists
from any party or from the user's own devices, and the invite is still inside its lifetime measured in
server time (receipt time minus `unsigned.age`; if `age` is missing, use the sync response's arrival
and `origin_server_ts` with a bounded skew allowance, and never treat a missing age as zero). Events
reached by pagination, `/context` or search never ring.

**Regression test [fault injection].** Block Fabric's network. nio sends `m.call.invite` then
`m.call.hangup`. Restore. Assert no alert. Repeat with the invite only, 2 minutes after a 60 s
lifetime: assert no alert. Repeat a live invite with Fabric's clock skewed +10 minutes via the
injectable clock: assert it rings. Have the proxy strip `unsigned.age` from an old invite delivered by
pagination: assert no ring.

---

### V3. Ringing does not stop when answered elsewhere or cancelled

**Symptom.** All devices except the one that answered keep ringing "until the end of the universe, or
the battery dies" (element-android#8178; "has been going on for years"). Ringing continues after
answering elsewhere (element-web#3935, 2017; #13277, 2020; #18588, 2021). Android rings forever after
an iOS caller gives up after 60 s (element-android#7837). A tablet rings forever after a permission
prompt (element-android#4066). The ringtone keeps going after declining a second call
(element-android#3638, #7772). Ringing continues when the caller hangs up (element-x-android#3014,
#4604). After a call was answered on desktop, the Android app sat on the incoming-call screen and synced
every 2 to 3 seconds for an hour, draining the battery (element-android#2163).

**Root cause.** Ringing is a UI state started by one event and stopped only by one specific other
event. Element Android stopped only on `m.call.hangup`, with no local timeout (element-android#7837).
Answers from the user's own other devices were not treated as terminal. Element X Android was not
syncing while screening the incoming call, so it never saw the cancel (fixed by ensuring the sync
service runs during ringing, element-x-android#4613) and needed to observe its own membership to stop
after answering elsewhere (element-x-android#3842).

**Triggers.** Multiple devices; caller timeout without hangup; network loss during ringing; app in
background during ringing.

**Affected.** element-web 2017 to 2021, element-android 2020 to 2023, element-x-android 2024 to 2025.

**Evidence.**
https://github.com/element-hq/element-android/issues/8178,
https://github.com/element-hq/element-web/issues/3935,
https://github.com/element-hq/element-web/issues/13277,
https://github.com/element-hq/element-android/issues/7837,
https://github.com/element-hq/element-android/issues/4066,
https://github.com/element-hq/element-x-android/pull/3842,
https://github.com/element-hq/element-x-android/pull/4613,
https://github.com/element-hq/element-android/issues/2163

**Classification.** ARCHITECTURAL. A ringing state machine with a timeout, owned by the sync owner.

**Invariant.** Every ring has a hard local deadline equal to the remaining lifetime. It stops on: an
answer, select_answer or reject from any of the user's devices; a hangup or cancel from the caller; a
MatrixRTC decline or the user's own membership appearing from another device; or the deadline. While
ringing, the sync owner keeps long-polling (it never switches to short polling to "catch up faster").
When the ring stops for any reason other than local answer, a single missed-call notification
replaces it (unless answered elsewhere).

**Regression test.** nio (Bob) calls Fabric's user. Case 1: a second nio session as Fabric's user
sends `m.call.answer`; assert the alert is withdrawn within one sync and no missed-call notification
appears. Case 2: Bob sends hangup; assert withdrawn plus missed-call notification. Case 3 [fault
injection]: drop Fabric's network after the invite; assert the alert ends at the lifetime deadline.
Count sync requests during ringing; assert at most one per long-poll period.

---

### V4. Call lifetime tied to UI components; duplicate sessions; wedged states

**Symptom.** Switching rooms mutes the call (element-web#31, 2015) and so does hiding the left panel
(element-web#621, 2016). Changing rooms while answering puts the video in the wrong room
(element-web#590). "Already in call" when not in a call (element-web#16932). Calls stuck in
"connecting" (element-web#25880). The call "continues" after hanging up (element-ios#5189). A call with
no buttons and no way to hang up (element-android#4144). Cannot rejoin a video room until restarting
the app (element-call#3561). Switching rooms during an Element Call kills the call, and rejoining then
sends duplicate joins and notify events until the user is disconnected and reconnected every few
seconds (element-web#31573, element-call#3646, #3648). White screen when hanging up
(element-web#23783).

**Root cause.** The call object is owned by a view (a React component, a widget iframe, an activity).
When the view unmounts or remounts, the call is muted, killed or duplicated. In 2025 Element Web's
widget messaging objects were never closed, so every video room widget with the same ID kept handling
widget API requests; one request sent three join events and the stale delayed leave events fired and
kicked the user (element-web#31598). State machines lacked transitions for error paths, so a failed
camera or a remote hangup left them in non-terminal states.

**Triggers.** Navigating while in a call; picture-in-picture; rejoining; camera errors; remote
hangup during setup.

**Affected.** element-web 2015 to 2025, element-ios 2021, element-android 2021, element-call 2025 to
2026.

**Evidence.**
https://github.com/element-hq/element-web/issues/31,
https://github.com/element-hq/element-web/issues/621,
https://github.com/element-hq/element-web/issues/16932,
https://github.com/element-hq/element-ios/issues/5189,
https://github.com/element-hq/element-android/issues/4144,
https://github.com/element-hq/element-call/issues/3561,
https://github.com/element-hq/element-web/issues/31573,
https://github.com/element-hq/element-web/pull/31598,
https://github.com/element-hq/element-call/issues/3646,
https://github.com/element-hq/element-web/issues/23783

**Classification.** ARCHITECTURAL. Calls are model objects in an explicit state machine, not views.

**Invariant.** Call sessions live in a registry outside the UI, at most one per (room, device). Each
session is an explicit state machine whose every state, including errors, has a path to `ended`.
Entering `ended` releases media capture, power assertions and network resources, and cancels any
pending delayed leave events. Views observe sessions and never own them; navigating, closing windows
or reopening a room cannot create, mute or end a session.

**Regression test.** Fuzz 1,000 random sequences of {start, answer, navigate to other room, close
window, reopen, remote hangup, local hangup, network drop, camera error} against a nio peer that
answers and hangs up. After each sequence ends, assert the registry is empty, no capture device is in
use (mock capture provider), and the proxy saw at most one membership join per session.

---

### V5. Incoming call alert lives in a UI widget, not a system alert

**Symptom.** The incoming-call box does not appear unless the user is in the right room
(element-web#19, 2015). Inbound calls are invisible if the room's sublist is collapsed
(element-web#2049, S-Critical, 2016). Call invites covered by the notification bar (element-web#3258).
Call notifications broken by an internal listener change (element-web#18335, js-sdk#1789 and #1858,
2021). Accepting from the OS banner opens a broken intent (element-x-android#3085). A plain banner with
no ringtone and no call UI on iOS (element-x-ios#4356). The screen stays locked on an incoming Riot
call (riot-android#2799).

**Root cause.** Ringing is a UI component reacting to UI events. When the component is not rendered,
not subscribed or subscribed to the wrong stream, nothing rings. For Fabric this is sharper still,
because the app may not be running at all.

**Evidence.**
https://github.com/element-hq/element-web/issues/19,
https://github.com/element-hq/element-web/issues/2049,
https://github.com/element-hq/element-web/issues/3258,
https://github.com/element-hq/element-web/issues/18335,
https://github.com/matrix-org/matrix-js-sdk/pull/1789,
https://github.com/matrix-org/matrix-js-sdk/pull/1858,
https://github.com/element-hq/element-x-android/issues/3085,
https://github.com/element-hq/element-x-ios/issues/4356,
https://github.com/element-hq/riot-android/issues/2799

**Classification.** ARCHITECTURAL. Ringing belongs to the sync owner (agent or app) and is presented
through the OS.

**Invariant.** The incoming-call alert is produced by the call state machine inside whichever process
owns sync, and presented as a system notification with Answer and Decline actions (plus an in-app
panel when the app is frontmost). Answer opens Fabric and joins; Decline sends `m.call.reject` (or the
RTC decline) without opening the UI. The alert does not depend on any window or room view existing.

**Regression test.** Agent only, app closed. nio calls. Assert the sink records an alert with Answer
and Decline actions. Invoke Decline; assert `m.call.reject` was sent and no window opened. Repeat and
invoke Answer; assert the app launches into the call screen and sends `m.call.answer`.

---

### V6. Glare and multi-device answer races

**Symptom.** Calling someone who is calling you breaks both calls: both ring, neither can answer,
buttons do nothing (element-web#773, 2016; #1206; #2199 "Call glare breaks catastrophically";
element-android#8049, 2023). Glare handled but leaves one-way media (element-web#17250) or both sides
showing outgoing calls (element-web#18538, 2021 regression). Overlapping calls need "busy" handling
(element-web#1964; matrix-ios-sdk#1342 adding the `user_busy` hangup reason in 2022).

**Root cause.** Each side's state machine was written for one call at a time. The v1 spec defines
glare resolution and `select_answer`, but implementations regressed whenever the call code was
refactored.

**Evidence.**
https://github.com/element-hq/element-web/issues/773,
https://github.com/element-hq/element-web/issues/2199,
https://github.com/element-hq/element-web/issues/17250,
https://github.com/element-hq/element-web/issues/18538,
https://github.com/element-hq/element-android/issues/8049,
https://github.com/element-hq/element-web/issues/1964,
https://github.com/matrix-org/matrix-ios-sdk/pull/1342

**Classification.** Partly ARCHITECTURAL. The registry from V4 must handle two sessions for one room
transiently and resolve them by the spec rule.

**Invariant.** When an outgoing and an incoming invite for the same room coexist, both sides apply the
spec's glare rule deterministically and converge on one call with two-way media. A user already in a
call answers new invites with a busy hangup or a "call waiting" alert, never a silent drop.

**Regression test.** Fabric and nio (Bob) send `m.call.invite` to each other within 100 ms. Assert
both state machines converge on the same `call_id` and the other invite is hung up with the spec
reason. With an aiortc peer (to be added), assert media flows both ways.

---

### V7. Media capture lifecycle and permissions

**Symptom.** "Couldn't start capturing media! Is your microphone set up and does this app have
permission?" (element-web#32373, open from 2019 until a 2026 fix). On macOS the Electron app never
asked for camera or microphone consent, so TCC denied capture silently (element-web#33994). The camera
light stays on after hanging up (element-web#231, 2015; #1310, 2016; element-call#596, 2022; #1324,
2023; element-web#28043, 2024). Old audio tracks are never closed and pile up per call
(element-web#19294). Users without webcams cannot answer (element-web#188, 2015 to 2021; #23511) and
Element Web never sends an SDP answer when there is no camera (element-web#23119, open). A video call
does not hang up when the camera is unavailable (element-web#17975). Starting a voice-only group call
switched the camera on (element-web#20212, fixed by #20234). Unplugging the chosen webcam stops any
stream from starting (element-call#3219). Element Call does not follow the macOS default input device
(element-call#3256) and on macOS was muted and could not be unmuted (element-call#3724). Screen sharing
fails without an error when permission is missing (element-call#242), shares the wrong window
(element-web#32003) or crashes (element-web#32075).

**Root cause.** Media capture was acquired by views and not reliably released; device selection was
remembered by ID without fallback; answers assumed the same media as the offer; OS permission was not
requested before capture and errors were reported as generic "microphone" problems.

**Evidence.**
https://github.com/element-hq/element-web/issues/32373,
https://github.com/element-hq/element-web/pull/33994,
https://github.com/element-hq/element-web/issues/28043,
https://github.com/element-hq/element-call/issues/1324,
https://github.com/element-hq/element-web/issues/19294,
https://github.com/element-hq/element-web/issues/188,
https://github.com/element-hq/element-web/issues/23119,
https://github.com/element-hq/element-web/issues/20212,
https://github.com/element-hq/element-call/issues/3219,
https://github.com/element-hq/element-call/issues/3256,
https://github.com/element-hq/element-call/issues/242

**Classification.** Partly ARCHITECTURAL. Capture ownership follows from V4's state machine; the rest
is local.

**Invariant.** Capture devices (AVFoundation, ScreenCaptureKit) are owned by exactly one call session
and released on every transition to `ended`. Fabric requests camera, microphone and screen-recording
authorisation before capture and maps each failure to a specific error (permission denied, no device,
device busy, network). Answering never requires a camera: a video invite can be answered audio-only,
with the SDP answer marking video `recvonly`. Voice calls never enable the camera. If a remembered
device is missing, Fabric falls back to the system default and follows default-device changes unless
the user pinned a device.

**Regression test.** With a mock capture provider reporting "no camera", nio sends a video
`m.call.invite`; Fabric answers; assert an `m.call.answer` is sent whose SDP has video `recvonly` or
`inactive` and audio `sendrecv`. After hangup, assert the mock reports no active capture. Deny
microphone authorisation in the mock; assert the error names the permission. (Media-flow checks need
the aiortc peer.)

---

### V8. TURN and ICE configuration, credential expiry, misleading errors

**Symptom.** Calls fail outside the LAN because TURN credentials were not renewed
(riot-android#1744, 50 comments, 2017). Calls fail with an authorisation error after
`turn_user_lifetime` expires (element-ios#7422). A homeserver advertising
`stun:host:3478?transport=udp`, which WebRTC rejects as an invalid URL, kills the call with
"Couldn't start capturing media" (element-desktop#1130; element-web#32141). TURNS with Let's Encrypt
certificates rejected (element-android#1533). DNS-over-TLS apps break WebRTC (element-android#3389).
Relay candidates never appear from mobile (element-android#2939). ICE failures in Element Call releases
(element-call#553). LAN to WAN calls fail (element-call#3014).

**Root cause.** TURN credentials were fetched once and reused past their TTL, with a seconds versus
milliseconds mismatch suspected in the refresh logic (js-sdk#1634). One invalid URI in the server's
list made `RTCPeerConnection` construction throw, and the error surfaced as a media permission failure.

**Evidence.**
https://github.com/element-hq/riot-android/issues/1744,
https://github.com/element-hq/element-ios/issues/7422,
https://github.com/matrix-org/matrix-js-sdk/pull/1634,
https://github.com/element-hq/element-desktop/issues/1130,
https://github.com/element-hq/element-web/issues/32141,
https://github.com/element-hq/element-android/issues/1533,
https://github.com/element-hq/element-android/issues/3389,
https://github.com/element-hq/element-call/issues/553

**Classification.** Local.

**Invariant.** TURN credentials from `/voip/turnServer` are cached with their `ttl` in seconds and
refreshed before 50% of the TTL elapses and at the start of every call if older than that. Each URI is
validated on its own; invalid ones are dropped with a logged warning, and the call proceeds with the
rest (or host candidates only). Errors from peer connection setup are reported as network or TURN
errors, never as microphone errors.

**Regression test.** Configure tuwunel's TURN settings with a short `turn_ttl`, a valid URI and an
invalid `stun:...?transport=udp` URI. Start a call from Fabric to nio; assert the call setup proceeds
(invite sent with candidates) and a warning is logged. After the TTL, start another call; assert a new
`/voip/turnServer` request was made.

---

### V9. MatrixRTC membership liveness, delayed events and media keys

**Symptom.** Participants missing for some users because a device's key changed (element-call#464,
"splitbrain", 2022). Calls stuck connecting for 30 s to minutes because Olm messages fail with bad MAC
(element-call#836). Users dropping in and out every 15 s (element-call#3646, #3648; element-web#31573).
Reconnection leaves a one-way video call (element-call#1890). After an upgrade, nobody can join calls
(element-web#33482). Element X cannot make calls at all on a server missing the RTC transport
configuration (synapse#19621, 39 comments).

**Root cause.** MatrixRTC membership is a state event kept alive by expiry or by MSC4140 delayed
leave events. Expiry was first computed with clock-skew corrections, then simplified to assume clocks
within 30 minutes (js-sdk#2446, #4340), and events without `unsigned.age` looked fresh forever
(js-sdk#3900). Synapse drops a delayed event if rate limiting hits when it fires, without retry
(synapse#18021). Duplicated sessions left stale delayed leaves that fired mid-call (element-web#31598).
Media encryption keys travel over to-device Olm, so every Olm problem (wedged sessions, stale device
lists, see notifications N3) becomes a missing participant.

**Evidence.**
https://github.com/element-hq/element-call/issues/464,
https://github.com/element-hq/element-call/issues/836,
https://github.com/element-hq/element-call/issues/3646,
https://github.com/element-hq/element-web/pull/31598,
https://github.com/matrix-org/matrix-js-sdk/pull/2446,
https://github.com/matrix-org/matrix-js-sdk/pull/4340,
https://github.com/matrix-org/matrix-js-sdk/pull/3900,
https://github.com/element-hq/synapse/issues/18021,
https://github.com/element-hq/element-call/issues/1043,
https://github.com/element-hq/synapse/issues/19621

**Classification.** ARCHITECTURAL, if Fabric implements MatrixRTC. Membership liveness and key
distribution touch the crypto owner and the lease.

**Invariant.** Membership liveness uses server-relative time and delayed-event heartbeats, never the
local clock alone. Exactly one delayed leave exists per session and is cancelled on session end.
Rate-limited delayed-event refreshes back off and retry without leaving the call. Media keys are sent
only by the crypto owner, re-sent when the participant set or their devices change, and a key
delivery failure is retried and surfaced, not silently tolerated.

**Regression test [fault injection].** Needs a LiveKit SFU and the RTC transport, so this is a later
milestone. Minimal signalling test now: Fabric publishes membership with a delayed leave on tuwunel (if
MSC4140 is supported; otherwise skip and record), then kill -9 Fabric; assert the leave appears after
the delay; restart; assert exactly one new membership and no duplicate delayed events.

---

### V10. Calls keep the machine awake or the sync loop hot

**Symptom.** The Electron app blocks system sleep immediately after start, without any call
(element-web#6814, 2018). The display could not sleep after a call (element-web#11264, 2019). After an
answered-elsewhere call, the phone synced every 2 to 3 seconds (element-android#2163, 10,000 sync
requests a day on the server).

**Evidence.**
https://github.com/element-hq/element-web/issues/6814,
https://github.com/element-hq/element-web/pull/11264,
https://github.com/element-hq/element-android/issues/2163

**Classification.** Local.

**Invariant.** Fabric holds a power assertion (`IOPMAssertion`) only while a call session is in an
active media state, and releases it on every transition to `ended`. The sync loop always long-polls,
and call state never shortens its timeout.

**Regression test.** After a call ends (nio hangs up), assert `pmset -g assertions` lists no Fabric
assertion and the proxy sees no more than one sync request per long-poll period over 5 minutes.

---

### V11. Signalling interop: versions, event type variants, call push rules

**Symptom.** Element sent `version: 1` as a number where the MSC says the string `"1"`
(element-web#22629). v0 calls broke after the v1 rewrite until a compatibility fix (js-sdk#1583).
Element X Android logged `org.matrix.msc4075.call.notify` as an unsupported event type and showed
nothing (element-x-android#5759). The call notify event was filtered out by push rules
(element-android#8945), and the room call push rule had to become an underride (js-sdk#3185).

**Evidence.**
https://github.com/element-hq/element-web/issues/22629,
https://github.com/matrix-org/matrix-js-sdk/pull/1583,
https://github.com/element-hq/element-x-android/issues/5759,
https://github.com/element-hq/element-android/pull/8945,
https://github.com/matrix-org/matrix-js-sdk/pull/3185

**Classification.** Local.

**Invariant.** Fabric sends spec-conformant call events and accepts the variants other clients send:
string or numeric `version`, v0 invites without `party_id`, stable and unstable call notify and RTC
notification types. Call-starting events are evaluated by the spec's call push rules and the ring
decision of V1, never dropped by an "unknown type" path.

**Regression test.** nio sends three invites: `version: "1"`, `version: 1`, and a v0 invite without
`party_id`; then an `m.call.notify` and an `org.matrix.msc4075.call.notify`. Assert each produces one
alert.

---

## What this means for Fabric's design

1. Calls are model objects in a registry owned by the sync owner, with explicit state machines whose
   every state reaches `ended`, and `ended` releases everything. Views only observe. (V4, V7, V10)
2. Call signalling is reduced over the whole sync batch, after decryption, with server-relative time.
   (V2, V3)
3. Call-starting events get a priority path with retrying decryption and a ring even when undecryptable
   in DMs. (V1)
4. The incoming-call alert is a system notification with actions, raised by the agent or the app,
   whichever owns sync. (V5)
5. If Fabric joins MatrixRTC calls, membership heartbeats and media key distribution go through the
   single crypto owner and survive rate limits and restarts. (V9)
6. Add a WebRTC peer that we did not write (for example aiortc) to `.tools/venv` so call tests can
   check real media, not only signalling.
