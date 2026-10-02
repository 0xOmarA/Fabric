# Failure modes: rooms, membership, invites, spaces, DMs

Research for Fabric (native macOS Matrix client). Corpus: the full public issue/PR
history of 21 Element/Matrix repos. Every link below was checked against the
harvested corpus.

## Overview

The digest matched 2837 complaint items for this domain.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1119 | element-meta | 90 |
| element-android | 210 | riot-android | 76 |
| synapse | 202 | element-call | 70 |
| element-ios | 197 | matrix-js-sdk | 61 |
| element-x-ios | 197 | matrix-ios-sdk | 24 |
| matrix-rust-sdk | 182 | hydrogen-web | 21 |
| element-x-android | 175 | sliding-sync | 21 |
| matrix-react-sdk | 169 | others | 23 |

By year: 2015=21, 2016=157, 2017=137, 2018=134, 2019=247, 2020=213, 2021=343,
2022=293, 2023=363, 2024=303, 2025=335, 2026=291. (Synapse dates are Dec 2023
transfer dates; the Synapse items themselves go back to 2016.)

The digest patterns are broad (`ban|kick`, `power level` also match moderation
and VoIP items), so the counts above overstate the domain. The failure modes
below come from targeted searches and reading the underlying issues and fix PRs.

How it changed over time:

- **2015-2017 (riot-web, riot-android, matrix-ios-sdk):** invites missing from the
  list until refresh ([element-web#5](https://github.com/element-hq/element-web/issues/5), 2015), invites that can't be rejected when
  the inviting server is dead ([element-web#4225](https://github.com/element-hq/element-web/issues/4225)), and the first `m.direct`
  semantics bugs: a room was a DM on one device and not on another
  ([riot-android#677](https://github.com/element-hq/riot-android/issues/677)), and DM status was lost after a crash ([riot-android#1398](https://github.com/element-hq/riot-android/issues/1398)).
- **2018:** lazy-loading of members shipped. Joins came back with incomplete state
  ([element-web#7303](https://github.com/element-hq/element-web/issues/7303)) and member lists were wrong ([element-web#7766](https://github.com/element-hq/element-web/issues/7766)).
- **2019:** room upgrades shipped. Both rooms showed in the list
  ([element-web#7992](https://github.com/element-hq/element-web/issues/7992)), tags weren't copied ([element-web#7993](https://github.com/element-hq/element-web/issues/7993)), and state
  desynced from the server ([element-web#8136](https://github.com/element-hq/element-web/issues/8136)).
- **2021:** Spaces launched (343 items that year). Grandchild rooms went missing
  ([element-web#17293](https://github.com/element-hq/element-web/issues/17293)), top-level spaces got "hijacked" ([element-meta#306](https://github.com/element-hq/element-meta/issues/306)),
  and migrations and bulk operations hit rate limits ([element-web#19362](https://github.com/element-hq/element-web/issues/19362)).
- **2022-2024:** the rewrite onto matrix-rust-sdk and sliding sync (Element X) hit
  the old bugs again: stuck invites ([element-x-ios#2181](https://github.com/element-hq/element-x-ios/issues/2181)), joined rooms missing
  from the list ([element-x-android#615](https://github.com/element-hq/element-x-android/issues/615)), history before an accepted invite
  missing ([element-x-ios#1240](https://github.com/element-hq/element-x-ios/issues/1240)), and Element X wiping users' `m.direct`
  ([matrix-rust-sdk#3410](https://github.com/matrix-org/matrix-rust-sdk/issues/3410)).
- **2024-2026:** a protocol-level fix (MSC4222 `state_after`) for state divergence
  ([matrix-js-sdk#4487](https://github.com/matrix-org/matrix-js-sdk/pull/4487)). Synapse still had `state_after` membership bugs in
  2026 ([synapse#19463](https://github.com/element-hq/synapse/pull/19463)). Room version 12 changed creator power semantics
  ([element-meta#2921](https://github.com/element-hq/element-meta/issues/2921), [synapse#18810](https://github.com/element-hq/synapse/issues/18810)).

The same failures keep coming back across a decade and across three generations
of SDK (js-sdk, ios/android SDKs, rust-sdk). That points to design causes rather
than one-off bugs:

1. Clients mutate a local copy of room state incrementally and have no
   authoritative way to resync a room.
2. Own membership is inferred indirectly.
3. Whole-document account data is overwritten without coordination.
4. Multi-step operations (create a DM, leave a space, upgrade a room) are not
   modelled as durable, resumable jobs.

---

## M1. Local room state diverges from server state (members, power levels, join rules) with no resync path

- **Severity:** critical, frequent. **ARCHITECTURAL** (data model and sync model).
- **Symptom:** members missing or shown as left, power levels reset to 0 after
  reconnect, the wrong join rules, and UTDs (unable-to-decrypt) for other people
  because the sender encrypted to an incomplete member list. Users fix it with
  "clear cache and reload".
- **Root cause:** state events were applied in arrival order, and several distinct
  causes fed that model:
  - **Timeline state applied as current state.** Clients applied state events from
    the sync timeline to "current state" as they arrived. On a forked DAG, or with
    old state arriving late from a disconnected server, the timeline does not
    represent current state ([synapse#16940](https://github.com/element-hq/synapse/issues/16940), [synapse#17050](https://github.com/element-hq/synapse/issues/17050)). js-sdk's fix
    was a breaking redesign: timeline events no longer touch room state, and only
    `state_after` does ([matrix-js-sdk#4487](https://github.com/matrix-org/matrix-js-sdk/pull/4487)). Its PR says this "fixes problems
    where state events in the timeline should not actually change the state of the
    room".
  - **Lazy-loading.** The client fetches out-of-band members separately (`/members`),
    then merges those with sync results under ad-hoc precedence rules:
    - A cached non-OOB `leave` overrode a fresh OOB result after a
      kick/invite/rejoin cycle ([synapse#19478](https://github.com/element-hq/synapse/issues/19478), fixed server-side in
      [synapse#19463](https://github.com/element-hq/synapse/pull/19463)).
    - A gappy (limited) incremental sync never invalidated the "full member list
      loaded" flag ([element-web#27285](https://github.com/element-hq/element-web/issues/27285)).
    - Conduit-family servers (tuwunel, Fabric's test server, belongs to this
      family) apply lazy-loading even on incremental syncs, so this path is hit
      routinely.
  - **Derived values cached on objects.** `RoomMember.powerLevel` was computed once
    and not recomputed after a reconnect or a leave/rejoin without reload
    ([matrix-js-sdk#5041](https://github.com/matrix-org/matrix-js-sdk/issues/5041), [matrix-js-sdk#4528](https://github.com/matrix-org/matrix-js-sdk/issues/4528)).
  - **Partial initial sync persisted.** A partial initial sync was written to the
    cache and never corrected ([element-web#16749](https://github.com/element-hq/element-web/issues/16749), [matrix-js-sdk#2817](https://github.com/matrix-org/matrix-js-sdk/issues/2817)).
  - **State resets.** Server-side state resets push old state down sync. The
    sliding-sync proxy could not tell old from new and could never self-heal
    ([sliding-sync#412](https://github.com/matrix-org/sliding-sync/issues/412)). Sliding sync's `$LAZY` membership missed reset-induced
    changes ([synapse#18782](https://github.com/element-hq/synapse/issues/18782)).
- **Consequence for E2EE:** the recipient set for Megolm comes from this member
  list:
  - 2016: new members were not encrypted to ([element-web#2156](https://github.com/element-hq/element-web/issues/2156),
    [element-web#2249](https://github.com/element-hq/element-web/issues/2249)).
  - 2022: "Memberlist out of sync in fresh DM" ([element-web#20962](https://github.com/element-hq/element-web/issues/20962)).
  - 2024: delayed membership in /sync caused UTDs ([matrix-js-sdk#4291](https://github.com/matrix-org/matrix-js-sdk/issues/4291)).
  - 2025: the iOS client "spontaneously forgot the majority of the room
    membership" ([element-ios#7904](https://github.com/element-hq/element-ios/issues/7904)).
  - 2026: "sender didn't know that recipient had joined" ([element-meta#3315](https://github.com/element-hq/element-meta/issues/3315))
    and "Does not encrypt to invited user" ([element-web#34787](https://github.com/element-hq/element-web/issues/34787)).
- **Triggers:**
  - lazy-loading combined with leave/kick/rejoin cycles
  - a gappy sync after the app was closed or the machine slept
  - Conduit/tuwunel lazy-loading semantics, or the server omitting your own member
    event ([element-web#22565](https://github.com/element-hq/element-web/issues/22565))
  - DAG forks and federation outages
  - state resets
  - sync processing crashing half-way
- **Affected:** element-web/js-sdk 2016-2026, element-ios (2025), sliding-sync
  proxy (2024), and Synapse itself (2024-2026).
- **Fix history:** many point fixes, then a redesign in js-sdk around MSC4222 in
  late 2024. Synapse's `state_after` was still missing memberships in Feb 2026
  ([synapse#19463](https://github.com/element-hq/synapse/pull/19463) links six related open issues). The failure recurs with every
  new server or sync mode.
- **Invariant:**
  - Room state is a keyed map `(type, state_key) -> event`. Only server-declared
    state snapshots replace entries: `state_after` (MSC4222), `state` blocks, or
    `GET /rooms/{id}/state`. Timeline events never mutate it.
  - Membership completeness is an explicit per-room value
    (`complete(asOf: token) | partial`). Any limited sync or reconnect makes it
    `partial`.
  - Encryption recipient sets are only computed from `complete` membership, and
    trigger a `/members?at=` refresh otherwise.
  - Derived values (power level, display name, DM-ness) are never stored on member
    objects. They are recomputed from current state.
  - Any room can be atomically re-fetched and replaced ("resync room").
- **Regression test:** tuwunel with three matrix-nio users and Fabric as Charlie.
  1. Reproduce the [synapse#19478](https://github.com/element-hq/synapse/issues/19478) sequence: Alice invites Bob and Charlie, both
     join, Charlie's Fabric switches away. Alice kicks Bob and kicks Charlie, then
     re-invites both. Bob rejoins, then Charlie rejoins.
  2. Assert Fabric's member list for the room equals nio's `joined_members`, and
     that a message Fabric sends is decryptable by Bob.
  3. Fault-injected variant: a proxy strips one `m.room.member` event from a
     limited incremental sync. Fabric must mark membership partial and re-fetch
     `/members` before encrypting.

## M2. Missing critical state makes the client send plaintext into an encrypted room

- **Severity:** critical (confidentiality), occasional. **ARCHITECTURAL** (state
  model and send path).
- **Symptom:** Fabric-equivalent clients sent unencrypted messages into E2EE rooms.
  The room also showed "Someone and N others" and no avatar, because other state
  was missing too.
- **Root cause:** encryption was a boolean derived from whatever local state
  happened to be present. When `m.room.encryption` was absent locally, the client
  concluded "not encrypted" with certainty. The causes varied:
  - Sync processing threw half-way, leaving a room with only `m.room.create` and
    `m.room.member` ([element-web#19705](https://github.com/element-hq/element-web/issues/19705)).
  - IndexedDB was full, so state was never persisted and encryption was "reported
    as disabled" ([element-web#6120](https://github.com/element-hq/element-web/issues/6120)).
  - A room upgrade desynced state ([element-web#8136](https://github.com/element-hq/element-web/issues/8136)).
  - Lazy-loading or partial state ([element-ios#5184](https://github.com/element-hq/element-ios/issues/5184),
    [element-android#5068](https://github.com/element-hq/element-android/issues/5068), [element-web#21729](https://github.com/element-hq/element-web/issues/21729)).
  - `joinRoom()` resolved before crypto was set up ([matrix-js-sdk#906](https://github.com/matrix-org/matrix-js-sdk/issues/906)).
  - After `enable_encryption()`, rust-sdk cached "not encrypted" until the remote
    echo arrived ([matrix-rust-sdk#3713](https://github.com/matrix-org/matrix-rust-sdk/pull/3713)).
- **Triggers:** a crash or exception in sync processing, disk full, room upgrade,
  lazy-loaded joins, sending immediately after join or after enabling encryption,
  and group DMs created with encryption set unreliably ([element-web#23415](https://github.com/element-hq/element-web/issues/23415)).
- **Affected:** riot-web 2017 ([element-web#3215](https://github.com/element-hq/element-web/issues/3215)), element-web 2018-2022,
  element-ios 2021, element-android 2022, rust-sdk 2024.
- **Fix history:** for years the fixes were patches (null guards, waiting for
  sync). rust-sdk then changed the model to a tri-state
  `EncryptionState::{Encrypted, NotEncrypted, Unknown}`, where `Unknown` forces an
  explicit state fetch ([matrix-rust-sdk#4777](https://github.com/matrix-org/matrix-rust-sdk/pull/4777), 2025). That was a type-level
  redesign.
- **Invariant:**
  - Encryption state is a three-valued enum, never a `Bool`.
  - Once a room is known encrypted, it stays encrypted forever: the flag lives in
    its own column, and no state replacement can clear it.
  - The send path refuses to send plaintext unless the state is `NotEncrypted`,
    confirmed from a complete server snapshot. `Unknown` blocks the send and
    issues `GET /rooms/{id}/state/m.room.encryption/`.
  - Room creation for DMs always includes `m.room.encryption` in
    `initial_state`.
- **Regression test:**
  1. tuwunel and nio: nio creates an encrypted room and invites Fabric. A proxy
     removes `m.room.encryption` from Fabric's join sync response.
  2. Fabric sends "hello". Assert the event on the server is `m.room.encrypted`
     and that Fabric issued the state GET.
  3. Second case: nio enables encryption, and Fabric sends within 50 ms of
     receiving the state event via sync. The message must be encrypted.
  4. Third case: SIGKILL Fabric between persisting `m.room.create` and the rest of
     the state (fault-injection hook). After restart the room must be `Unknown`,
     not `NotEncrypted`.

## M3. Own membership inferred from sync sections and stripped stores: invites stuck, ghost invites, wrong room kind after leave and re-invite

- **Severity:** major, frequent. **ARCHITECTURAL** (membership state machine).
- **Symptom:**
  - Invites that can't be accepted or rejected, and that persist after being
    rejected or accepted on another device.
  - A re-invite to a previously left room is reported as "Left" instead of
    "Invited".
  - Joined rooms show as "invited" after restart.
  - Invites reappear after rejection.
  - Clearing the cache fixes it.
- **Root cause:**
  - **Membership taken from the sync section.** The SDK set the user's membership
    from *which section* of the sync response a room appeared in, not from the
    `m.room.member` state event ([matrix-rust-sdk#507](https://github.com/matrix-org/matrix-rust-sdk/issues/507)). A room the bot had left
    stayed `Room::Left` when re-invited ([matrix-rust-sdk#505](https://github.com/matrix-org/matrix-rust-sdk/issues/505), fixed by
    [matrix-rust-sdk#547](https://github.com/matrix-org/matrix-rust-sdk/pull/547)).
  - **Two room stores.** Stripped (invite) and full state lived in two stores, and
    a room could end up in both. After restart, a joined room was classified as
    invited ([matrix-rust-sdk#978](https://github.com/matrix-org/matrix-rust-sdk/issues/978), fixed by [matrix-rust-sdk#979](https://github.com/matrix-org/matrix-rust-sdk/pull/979)).
  - **Same bug server-side.** The sliding-sync proxy's per-user room metadata never
    reset `IsLeft=false` on a second invite, so invites were never delivered
    ([sliding-sync#66](https://github.com/matrix-org/sliding-sync/issues/66), fixed by [sliding-sync#91](https://github.com/matrix-org/sliding-sync/pull/91)).
  - **Server-dependent rejection echo.** For a remote invite where the remote is
    unreachable, Synapse "flags it as rejected locally" but did not tell the client
    via /sync ([element-web#3743](https://github.com/element-hq/element-web/issues/3743), 2017-2020). Clients only hid an invite once a
    `leave` came back in /sync ([element-web#16931](https://github.com/element-hq/element-web/issues/16931)). That forced servers to
    fabricate leave events, which Conduit-family servers do not always do.
  - **Undocumented errors leave invites stuck forever.** If the room was banned or
    deleted, `/leave` returns an undocumented `404 M_UNKNOWN "Not a known room"`
    ([element-android#4720](https://github.com/element-hq/element-android/issues/4720)). If the inviting server timed out the federation
    invite, accept returns 403 and reject is also broken ([element-meta#1513](https://github.com/element-hq/element-meta/issues/1513)).
- **Triggers:** reject or accept on another device ([element-android#8880](https://github.com/element-hq/element-android/issues/8880),
  [element-web#25428](https://github.com/element-hq/element-web/issues/25428), [element-x-ios#2181](https://github.com/element-hq/element-x-ios/issues/2181)), a dead or slow inviting server
  ([element-web#4225](https://github.com/element-hq/element-web/issues/4225), [riot-android#1223](https://github.com/element-hq/riot-android/issues/1223), [element-web#14722](https://github.com/element-hq/element-web/issues/14722)), room
  deletion by an admin, appservice invite spam ([element-web#3462](https://github.com/element-hq/element-web/issues/3462), 30 stuck
  invites), invite-then-join races ([element-meta#1360](https://github.com/element-hq/element-meta/issues/1360)), and accepting
  quickly from the list ([element-x-ios#1420](https://github.com/element-hq/element-x-ios/issues/1420)).
- **Affected:** every generation from 2015 ([element-web#5](https://github.com/element-hq/element-web/issues/5)) to 2024
  ([element-android#8880](https://github.com/element-hq/element-android/issues/8880)), across web, Android, iOS, Element X, the
  sliding-sync proxy and Synapse.
- **Fix history:** each SDK patched its own variant. Nobody standardised a state
  machine, so the bug recurred in each rewrite.
- **Invariant:**
  - Own membership per room is an enum (`invited(stripped) | joined | left |
    banned | knocked`) driven only by our own `m.room.member` events (by `state_key`
    and stream order) and by definitive HTTP outcomes.
  - Stripped invite state is stored apart from room state and deleted on any
    transition out of `invited`.
  - "Dismiss locally" is always available for invites: it covers `404 M_NOT_FOUND`
    or `M_UNKNOWN` on leave, a 403 on accept after an invite has gone stale, and
    unreachable servers. It is persisted so the invite stays hidden until a newer
    invite event arrives.
  - Any room missing from a fresh full sync's invite or join lists is reconciled
    to `left`.
- **Regression test:**
  1. Two Fabric-independent paths: nio invites Fabric. A second nio session for
     Fabric's user rejects the invite. Assert Fabric's invite disappears within one
     sync.
  2. Fabric leaves room R, nio re-invites. Assert Fabric shows R as invited, and
     that accept works.
  3. Fault injection: the proxy answers Fabric's `POST /leave` with
     `404 {"errcode":"M_UNKNOWN","error":"Not a known room"}`. The invite must be
     dismissible, must stay dismissed across restart, and must reappear only if a
     new invite event arrives.

## M4. Join, leave and create return before the room exists locally; federated joins time out and are abandoned

- **Severity:** major, frequent. **ARCHITECTURAL** (operation model and sync
  reconciliation).
- **Symptom:**
  - The join spinner never ends, or a joined room shows a "preview / join" screen
    or a blank view.
  - A newly created room can't be opened and is missing from the list.
  - The "Currently joining 1 room" indicator gets stuck ([element-web#17656](https://github.com/element-hq/element-web/issues/17656)).
  - Accepting an invite deadlocked the app until the OS killed it
    ([element-x-ios#2957](https://github.com/element-hq/element-x-ios/issues/2957)).
  - Federated joins that "fail" actually succeed minutes later.
- **Root cause:**
  - **HTTP response treated as completion.** The HTTP response of `/join` or
    `/createRoom` was treated as completion, while the local model only updated
    when the room arrived via sync. rust-sdk offered no guarantee that a joined
    room appears in `get_joined_room` after `join_room_by_id_or_alias` returned
    ([matrix-rust-sdk#267](https://github.com/matrix-org/matrix-rust-sdk/issues/267)), and fixed it by creating local room records from
    the response ([matrix-rust-sdk#1022](https://github.com/matrix-org/matrix-rust-sdk/pull/1022), [matrix-rust-sdk#1134](https://github.com/matrix-org/matrix-rust-sdk/pull/1134), 2022). A
    parallel attempt made calls wait for the sync echo ([matrix-rust-sdk#868](https://github.com/matrix-org/matrix-rust-sdk/pull/868)).
  - **Alias joins created duplicates.** js-sdk created a duplicate `Room` object
    when joining by alias a room it was already in ([matrix-js-sdk#3747](https://github.com/matrix-org/matrix-js-sdk/pull/3747)).
  - **Joins abandoned on timeout.** Federated joins "can easily take minutes", but
    Element treated a timeout as failure ([element-web#15164](https://github.com/element-hq/element-web/issues/15164), Z-Chronic), and
    only retried on 504 from 2019, and on Cloudflare's 524 from 2023
    ([element-web#8776](https://github.com/element-hq/element-web/issues/8776), [matrix-react-sdk#11296](https://github.com/matrix-org/matrix-react-sdk/pull/11296)).
  - **Server-side join limitations.**
    - Partial-state ("faster") joins in Synapse mean `/members` and `/messages`
      can block or be incomplete for minutes ([synapse#14587](https://github.com/element-hq/synapse/issues/14587),
      [synapse#13504](https://github.com/element-hq/synapse/issues/13504)).
    - Events sent immediately after joining can be soft-failed
      ([synapse#10066](https://github.com/element-hq/synapse/issues/10066)).
- **Triggers:** large or federated rooms ([element-web#6619](https://github.com/element-hq/element-web/issues/6619): "never succeeds"),
  joining by alias, joining from a link, accepting from a push, slow homeservers
  ([element-meta#1383](https://github.com/element-hq/element-meta/issues/1383)), rejoining after a recent leave ([synapse#8036](https://github.com/element-hq/synapse/issues/8036)), and
  opaque federation errors ([element-meta#2593](https://github.com/element-hq/element-meta/issues/2593)).
- **Affected:** element-web 2016-2026 (the `Joined room shows preview` regression
  in [element-web#21661](https://github.com/element-hq/element-web/issues/21661), 2022; a blank view in [element-web#23598](https://github.com/element-hq/element-web/issues/23598)),
  Element X iOS and Android in 2023 ([element-x-android#615](https://github.com/element-hq/element-x-android/issues/615),
  [element-x-ios#1090](https://github.com/element-hq/element-x-ios/issues/1090), [element-x-ios#1420](https://github.com/element-hq/element-x-ios/issues/1420)), and rust-sdk 2021-2022.
- **Fix history:** a sequence of local patches: retry lists, response-driven room
  creation. The underlying cause, no pending-operation model, was never addressed
  in Element Web.
- **Invariant:**
  - Membership changes are durable pending operations
    (`joining(since:) | leaving | creating`) shown with local echo.
  - They resolve when the corresponding membership is observed in sync, or by a
    definitive error.
  - A timeout or 5xx keeps the operation pending and retries with backoff, and
    the room appears as soon as either the HTTP response or sync reports it.
  - Alias joins resolve the alias to a room ID first, then reuse the existing
    record.
- **Regression test:**
  1. tuwunel: nio creates a public room with alias `#r:localhost`. Fabric joins by
     alias.
  2. Assert the room is in Fabric's list and its timeline opens within 1 s, before
     or after the sync echo, and that no duplicate room record exists (unique
     room ID in the store).
  3. Fault injection: the proxy forwards `/join` to tuwunel but returns 504 to
     Fabric. Fabric must not show an error dialog, must keep a "joining" state,
     and must end in `joined` once sync delivers the membership.
  4. Kill Fabric mid-join. On restart the pending join must be resumed or
     reconciled.

## M5. DM identity stored in whole-document `m.direct` account data: clobbered, wiped, mis-parsed

- **Severity:** major (silent data loss of DM categorisation, which also changes
  notification defaults). **ARCHITECTURAL** (account-data write model and
  parsing).
- **Symptom:**
  - "My people section disappeared": all DMs reclassified as rooms on every
    client.
  - DM lists empty because one entry is malformed.
  - A room is a DM for one participant and a group for the other.
- **Root cause:**
  - **Unsafe read-modify-write.** `m.direct` is one JSON document per account. To
    add a DM a client must GET the latest copy, modify it and PUT it back.
    rust-sdk/Element X did a PUT from a stale or empty local copy and wiped users'
    DMs, which was traced to the Element X user-agent from server logs
    ([matrix-rust-sdk#3410](https://github.com/matrix-org/matrix-rust-sdk/issues/3410), [element-meta#2035](https://github.com/element-hq/element-meta/issues/2035), [element-x-ios#1663](https://github.com/element-hq/element-x-ios/issues/1663)). The
    fix was to never PUT if the previous event failed to deserialize
    ([matrix-rust-sdk#3634](https://github.com/matrix-org/matrix-rust-sdk/pull/3634)) and to fetch from the server first
    ([matrix-rust-sdk#2553](https://github.com/matrix-org/matrix-rust-sdk/pull/2553)).
  - **Excessive writes.** Element Web re-wrote `m.direct` on every member state
    change ([element-web#7298](https://github.com/element-hq/element-web/issues/7298), 2018) and on composer typing
    ([element-web#24059](https://github.com/element-hq/element-web/issues/24059), 2022, fixed by [matrix-react-sdk#9805](https://github.com/matrix-org/matrix-react-sdk/pull/9805)).
  - **Strict parsing.** Emails and `[object Object]` ended up as keys or values
    ([element-web#7484](https://github.com/element-hq/element-web/issues/7484), [element-web#7485](https://github.com/element-hq/element-web/issues/7485), [element-web#27630](https://github.com/element-hq/element-web/issues/27630)). rust-sdk
    then rejected the *whole* document when one key was an email, so the People
    filter was empty ([element-x-ios#3489](https://github.com/element-hq/element-x-ios/issues/3489), [element-x-android#3818](https://github.com/element-hq/element-x-android/issues/3818), fixed by
    [matrix-rust-sdk#4228](https://github.com/matrix-org/matrix-rust-sdk/pull/4228) after a Ruma change). A room ID for a non-existent
    room caused the entire map to be ignored ([element-x-android#3659](https://github.com/element-hq/element-x-android/issues/3659),
    [matrix-rust-sdk#4125](https://github.com/matrix-org/matrix-rust-sdk/issues/4125)). Element Web still soft-crashed in 2026 on
    non-array values ([element-web#34563](https://github.com/element-hq/element-web/pull/34563)).
  - **No convergence across devices.** Invitee devices relied on `is_direct` in
    the invite and on account data written by the inviter's other clients
    ([element-web#4425](https://github.com/element-hq/element-web/issues/4425), [riot-android#677](https://github.com/element-hq/riot-android/issues/677), [matrix-ios-sdk#994](https://github.com/matrix-org/matrix-ios-sdk/pull/994),
    [element-x-ios#3958](https://github.com/element-hq/element-x-ios/issues/3958)).
- **Triggers:** two clients editing concurrently, a client starting with an empty
  cache, malformed entries written by other clients, local placeholder room IDs
  leaking into `m.direct` ([element-android#8640](https://github.com/element-hq/element-android/issues/8640)), and crash recovery
  ([riot-android#1398](https://github.com/element-hq/riot-android/issues/1398)).
- **Affected:** riot-android 2016-2017, element-web 2017-2026, matrix-ios-sdk 2021,
  rust-sdk and Element X 2023-2025.
- **Fix history:** patches in each SDK. The spec still uses whole-document PUTs, so
  every new client can reintroduce the bug.
- **Invariant:**
  - All account-data writes go through a serial writer that, for merge-type
    documents (`m.direct`, `m.ignored_user_list`, `m.push_rules` edits,
    `m.room.power_levels`, `m.space.child` sets), fetches the latest server value
    immediately before writing and applies a minimal patch.
  - It aborts if the latest value is unknown.
  - Parsing is per entry and lenient: unknown or invalid entries are kept verbatim
    and round-tripped.
  - A unit test proves that a malformed entry never drops valid ones.
- **Regression test:**
  1. tuwunel: seed `m.direct` with valid entries, an email key and a non-array
     value.
  2. Fabric starts with an empty store. Assert DMs from valid entries are
     classified as DMs.
  3. nio and Fabric concurrently mark different rooms as DMs, 100 iterations with
     random interleaving. The final server `m.direct` must contain all entries and
     preserve the malformed ones.
  4. Fault injection: the proxy fails Fabric's GET of `m.direct` with 500. Fabric
     must not PUT.

## M6. Starting a DM is a non-atomic multi-step flow: duplicates, lost first messages and drafts, inconsistent encryption

- **Severity:** major. Mostly **ARCHITECTURAL** (operation model). The UI pieces
  are local.
- **Symptom:**
  - A new DM is created although one exists ([element-web#19168](https://github.com/element-hq/element-web/issues/19168),
    [element-web#13600](https://github.com/element-hq/element-web/issues/13600), [sliding-sync#325](https://github.com/matrix-org/sliding-sync/issues/325)).
  - Re-messaging someone who left creates a new room "with no history", which was
    flagged as data loss ([element-web#19079](https://github.com/element-hq/element-web/issues/19079)).
  - The composer draft is discarded in the not-yet-created "pre-DM"
    ([element-web#27975](https://github.com/element-hq/element-web/issues/27975)).
  - The first message is unencrypted ([element-web#28094](https://github.com/element-hq/element-web/issues/28094)) or the Megolm
    session goes only to our own device ([element-x-ios#1275](https://github.com/element-hq/element-x-ios/issues/1275)).
  - A DM is encrypted on one side only ([element-web#19705](https://github.com/element-hq/element-web/issues/19705)) or created
    encrypted when the peer can't decrypt ([element-web#24995](https://github.com/element-hq/element-web/issues/24995)).
- **Root cause:** DM start was a sequence:
  1. Look up an existing DM (heuristics over `m.direct` and membership).
  2. Create the room.
  3. Invite.
  4. Enable encryption.
  5. Update `m.direct`.
  6. Send.

  Any step could fail or race with sync. Element Web deferred room creation until
  the first message ([element-web#16031](https://github.com/element-hq/element-web/issues/16031)), which created a local-only room
  state whose drafts weren't persisted and whose group-DM text was wrong
  ([element-web#23162](https://github.com/element-hq/element-web/issues/23162), [element-web#23196](https://github.com/element-hq/element-web/issues/23196)).
- **Triggers:** the peer left the DM, a slow server, room creation racing the
  first send, multi-person DMs, and starting from different entry points.
- **Affected:** element-web 2020-2025, Element X 2023-2025. Element X added a
  confirmation alert before creating a new DM ([element-x-ios#3730](https://github.com/element-hq/element-x-ios/pull/3730)), which is
  a UX mitigation, not a fix.
- **Invariant:**
  - "Open DM with U" is one function. It looks up existing joined/invited rooms
    where U is the sole other member and DM-flagged, preferring the most recently
    active one.
  - It creates the room with `is_direct`, `invite` and an `m.room.encryption`
    `initial_state` in one `createRoom` call.
  - The draft is stored keyed by the target user until the room ID exists, then
    migrated.
  - The first message waits for the room's encryption state and the invitee's
    device list.
- **Regression test:**
  1. tuwunel: Fabric starts a DM with nio user U, types a draft, navigates away
     before sending, and returns. The draft must be intact.
  2. Fabric sends. nio must decrypt the first message.
  3. Fabric "starts DM with U" again and must open the same room, with no second
     `createRoom` request.
  4. U leaves, and Fabric "messages U". The resulting behaviour (re-invite into
     the existing room vs a new room) must be deterministic, and the old history
     must stay reachable.

## M7. Space graph computed from partial or late state: missing rooms, hijacked top-level spaces, slow or expiring hierarchy, panics in ordering

- **Severity:** major, frequent since 2021. **ARCHITECTURAL** (derived index and
  sync scope).
- **Symptom:**
  - Rooms not shown in their space, especially grandchildren via an unjoined
    subspace ([element-web#17293](https://github.com/element-hq/element-web/issues/17293), open since 2021 with 27 reactions).
  - All rooms and spaces disappear ([element-web#19504](https://github.com/element-hq/element-web/issues/19504),
    [element-web#23160](https://github.com/element-hq/element-web/issues/23160)).
  - Adding a room to a space "doesn't work" ([element-web#20045](https://github.com/element-hq/element-web/issues/20045)).
  - Clicking a space bounces to the wrong space ([element-web#20425](https://github.com/element-hq/element-web/issues/20425)).
  - A space you admin silently becomes a subspace of someone else's space
    ([element-meta#306](https://github.com/element-hq/element-meta/issues/306)).
  - Space room lists are very slow ([synapse#11694](https://github.com/element-hq/synapse/issues/11694), [element-meta#616](https://github.com/element-hq/element-meta/issues/616)).
  - Hierarchy pagination fails after 5 minutes with "Unknown pagination token"
    ([element-web#22138](https://github.com/element-hq/element-web/issues/22138), [synapse#17340](https://github.com/element-hq/synapse/issues/17340)).
- **Root cause:**
  - **Built from incomplete state.** The graph comes from `m.space.child` and
    `m.space.parent` state across many rooms, yet clients only have state for
    joined rooms, and with sliding sync only for requested `required_state`.
  - **Edges not followed.** Element Web did not follow edges through unjoined
    intermediate spaces, ignored parent-only links ([element-web#22496](https://github.com/element-hq/element-web/issues/22496)), and
    did not treat redacted child events as removal ([element-web#31746](https://github.com/element-hq/element-web/issues/31746)).
  - **New state types not backfilled.** When rust-sdk added `m.space.*` to
    `required_state`, Synapse did not send it for already-synced rooms. Element X
    had to ship a migration that expires sliding-sync sessions to backfill state
    ([element-x-ios#4482](https://github.com/element-hq/element-x-ios/pull/4482)). Synapse only sends rooms with newly requested
    `required_state` after other activity ([synapse#18844](https://github.com/element-hq/synapse/issues/18844)).
  - **Non-transitive ordering.** The space-children comparator (spec: `order`
    string, then timestamp, then room ID) was not transitive. Rust's sort panicked
    ("user-provided comparison function does not correctly implement a total
    order"), fixed with property tests ([matrix-rust-sdk#5783](https://github.com/matrix-org/matrix-rust-sdk/issues/5783),
    [matrix-rust-sdk#6434](https://github.com/matrix-org/matrix-rust-sdk/pull/6434)).
- **Triggers:** joining a space without its subspaces, community-to-space
  migration, adding rooms concurrently (rate limits, see M11), cycles, long
  `/hierarchy` browsing, and adding new state types to the sync request.
- **Affected:** element-web 2021-2026, element-ios and element-android 2021-2022
  ([element-ios#5432](https://github.com/element-hq/element-ios/issues/5432)), Element X 2025-2026, Synapse.
- **Invariant:**
  - The space graph is a derived index rebuilt from persisted `m.space.child` and
    `m.space.parent` state. Edges are valid per spec (child edge from a joined
    space, parent edge validated by the sender's power level in the parent). It
    has cycle detection and a comparator proven total by property tests.
  - Unjoined intermediate spaces are resolved via cached `/hierarchy` results with
    explicit staleness.
  - Changing which state types Fabric needs (a "sync schema version") forces a
    re-fetch of those state types for all rooms.
  - Hierarchy pagination restarts transparently on `M_INVALID_PARAM` (unknown
    token).
- **Regression test:**
  1. tuwunel: nio builds space S, then subspace T (nio not joined to T as Fabric's
     user), then room R in T. Fabric joins S and R but not T.
  2. Assert R appears under S in Fabric's space filter.
  3. Create cycle A→B→A. Fabric must not hang or crash.
  4. Property test over random `order` strings, timestamps and IDs: sort is total
     and stable.
  5. Fault injection: the proxy returns `400 M_INVALID_PARAM` for a `/hierarchy`
     `from` token. Fabric restarts pagination without an error.

## M8. Room upgrades and tombstones: duplicate rooms, lost settings, failed follow, loops, room-version semantics

- **Severity:** major, occasional (spikes when big rooms upgrade). Partly
  **ARCHITECTURAL** (a room "version chain" as a first-class concept).
- **Symptom:**
  - Both old and new rooms appear in the list ([element-web#7992](https://github.com/element-hq/element-web/issues/7992), 2019, and
    again in Element X 2025 per [matrix-rust-sdk#5050](https://github.com/matrix-org/matrix-rust-sdk/issues/5050)).
  - Tags and notification settings are not carried over ([element-web#7993](https://github.com/element-hq/element-web/issues/7993),
    [element-meta#602](https://github.com/element-hq/element-meta/issues/602), [element-x-android#5797](https://github.com/element-hq/element-x-android/issues/5797),
    [element-meta#3039](https://github.com/element-hq/element-meta/issues/3039)).
  - Stuck badges from the old room ([element-web#11859](https://github.com/element-hq/element-web/issues/11859)) and mentions in a
    tombstoned room not surfaced ([element-web#10500](https://github.com/element-hq/element-web/issues/10500)).
  - "The conversation continues here" fails with a generic error because no
    `via` was sent ([element-x-android#5152](https://github.com/element-hq/element-x-android/issues/5152)).
  - Upgrading desynced state, causing plaintext sends ([element-web#8136](https://github.com/element-hq/element-web/issues/8136)).
  - Tombstoned spaces were not honoured ([element-web#32669](https://github.com/element-hq/element-web/issues/32669)).
  - Upgrading a v12 room to a lower version reset the creator's power level to 0
    ([synapse#18810](https://github.com/element-hq/synapse/issues/18810)).
- **Root cause:** upgrades were bolted on: each feature (room list, notifications,
  breadcrumbs, pills) separately needed `findPredecessor` logic
  ([matrix-react-sdk#10067](https://github.com/matrix-org/matrix-react-sdk/pull/10067), [matrix-react-sdk#10297](https://github.com/matrix-org/matrix-react-sdk/pull/10297)). rust-sdk later added
  explicit predecessor/successor APIs and a dedupe filter
  ([matrix-rust-sdk#5070](https://github.com/matrix-org/matrix-rust-sdk/pull/5070), [matrix-rust-sdk#5084](https://github.com/matrix-org/matrix-rust-sdk/pull/5084)), and validation of
  upgrade loops and mergers. Its first version threw errors that stopped sync and
  was replaced by "ignore invalid state events" ([matrix-rust-sdk#5150](https://github.com/matrix-org/matrix-rust-sdk/pull/5150),
  [matrix-rust-sdk#5186](https://github.com/matrix-org/matrix-rust-sdk/pull/5186), [matrix-rust-sdk#5209](https://github.com/matrix-org/matrix-rust-sdk/pull/5209)). Dedupe still failed after
  joining the successor ([matrix-rust-sdk#5985](https://github.com/matrix-org/matrix-rust-sdk/issues/5985)).
- **Triggers:** an upgrade while offline, an unjoined successor, cross-server
  successors (need `via`), spaces containing upgraded rooms ([element-web#18770](https://github.com/element-hq/element-web/issues/18770)),
  malicious or buggy loops, and the v12 creator model.
- **Affected:** element-web 2019-2026, Element X 2023-2025, Synapse 2025.
- **Invariant:**
  - Fabric models `RoomChain` (predecessor and successor links from
    `m.room.create` and `m.room.tombstone`), detecting loops and mergers without
    failing sync.
  - The list shows one entry per chain: the newest joined member, else the
    tombstoned room with a "join successor" action using `via = [server of
    tombstone sender]`.
  - Per-room user settings (tags, push rule overrides, notification level) are
    copied to the successor on join.
  - Unreads are aggregated across the chain until the old room is read.
- **Regression test:**
  1. tuwunel: room R with Fabric favourited and set to mentions-only. nio upgrades
     R (`POST /upgrade`).
  2. Fabric follows. Assert the list shows exactly one entry, the successor has
     the favourite tag and mentions-only rule, and the old room's unread state
     clears after reading.
  3. Synthetic loop: two rooms whose tombstones point at each other, created via
     the admin API or a proxy rewriting state. Fabric must keep syncing.

## M9. Power levels and authorization evaluated inconsistently on the client

- **Severity:** major, occasional. **ARCHITECTURAL** in the sense that permission
  logic must be a single pure function of current state.
- **Symptom:**
  - Moderators shown as regular users after rejoin or reconnect
    ([matrix-js-sdk#4528](https://github.com/matrix-org/matrix-js-sdk/issues/4528), [matrix-js-sdk#5041](https://github.com/matrix-org/matrix-js-sdk/issues/5041)).
  - Admins unable to edit settings when a power level is stored as `"100"`
    ([element-web#11012](https://github.com/element-hq/element-web/issues/11012)).
  - A TypeError when power levels have an unusual shape ([element-web#10212](https://github.com/element-hq/element-web/issues/10212)).
  - Power-level edits lost on first attempt ([element-web#19285](https://github.com/element-hq/element-web/issues/19285)) or reset in
    the UI when a message arrives ([element-web#7111](https://github.com/element-hq/element-web/issues/7111)).
  - Editing power levels hung Element X ([element-x-ios#3048](https://github.com/element-hq/element-x-ios/issues/3048)).
  - "Last admin" checks wrong in v12 rooms ([matrix-rust-sdk#5832](https://github.com/matrix-org/matrix-rust-sdk/issues/5832),
    [matrix-rust-sdk#6028](https://github.com/matrix-org/matrix-rust-sdk/issues/6028), [matrix-rust-sdk#6036](https://github.com/matrix-org/matrix-rust-sdk/pull/6036)).
  - In 2017 a "send message: Admin" setting sometimes still let users send
    ([element-web#5177](https://github.com/element-hq/element-web/issues/5177)).
- **Root cause:**
  - Derived power level cached on member objects.
  - UI forms editing a local copy of `m.room.power_levels` that was overwritten by
    sync (read-modify-write).
  - Strict typed parsing that differs from the room version's tolerance.
  - Room version 12 (MSC4289) making creators infinitely privileged, which needed
    changes in every client in 2025 ([element-meta#2921](https://github.com/element-hq/element-meta/issues/2921),
    [matrix-js-sdk#4937](https://github.com/matrix-org/matrix-js-sdk/pull/4937), [element-x-android#5832](https://github.com/element-hq/element-x-android/pull/5832)).
- **Triggers:** leave/rejoin without reload, reconnect after a long offline period,
  non-integer power levels written by other tools, concurrent admins editing, and
  v12 rooms.
- **Invariant:**
  - `capabilities(user, room) = f(roomVersion, createEvent, powerLevels)` is
    computed from current state on demand (memoised by state hash).
  - Power-level edits are applied as patches to the latest server state at
    submit time.
  - Parsing follows the room-version rules (accepting string integers where old
    room versions allow), and creators in v12+ rank above any integer.
- **Regression test:**
  1. tuwunel v12 room created by nio. Fabric joins as moderator (PL 50). Assert
     Fabric's capabilities match the spec table for each action, including that
     it cannot change the creator.
  2. nio sets a user's power level to the string `"100"` in a room v1 (if tuwunel
     allows). Fabric treats it as 100.
  3. Fabric opens power-level settings, nio changes another user's power level,
     Fabric saves its own change. Both changes must persist on the server.

## M10. History around membership transitions: missing pre-invite history, pre-join UTDs shown as errors, rejoin gaps

- **Severity:** major, frequent in Element X 2023-2024. Partly **ARCHITECTURAL**
  (timeline reset on membership change).
- **Symptom:**
  - After accepting an invite only messages after the join are visible, although
    history visibility allows more ([element-x-ios#1170](https://github.com/element-hq/element-x-ios/issues/1170),
    [element-x-ios#1240](https://github.com/element-hq/element-x-ios/issues/1240), [element-x-ios#2024](https://github.com/element-hq/element-x-ios/issues/2024)).
  - Back-pagination claims "start of timeline" ([matrix-rust-sdk#2302](https://github.com/matrix-org/matrix-rust-sdk/issues/2302)).
  - New members silently can't see recent history ([element-web#16074](https://github.com/element-hq/element-web/issues/16074)).
  - History hidden after a kick ([element-meta#465](https://github.com/element-hq/element-meta/issues/465)).
  - Element Web hid all pre-join history at the first UTD ([element-web#22544](https://github.com/element-hq/element-web/issues/22544)).
  - A rejoined room is missing events ([synapse#15717](https://github.com/element-hq/synapse/issues/15717)).
  - Keys shared on invite were ignored ([element-x-ios#1842](https://github.com/element-hq/element-x-ios/issues/1842),
    [element-meta#748](https://github.com/element-hq/element-meta/issues/748)).
  - Restricted-join users can't read encrypted history ([element-meta#646](https://github.com/element-hq/element-meta/issues/646)).
- **Root cause:** sliding sync delivered a short timeline on join, and the
  paginator's "start reached" state was not reset when a limited timeline
  arrived ([matrix-rust-sdk#3974](https://github.com/matrix-org/matrix-rust-sdk/pull/3974)). Element Web treated pre-join UTDs as
  history boundaries. As far back as 2015, viewing history after an invite needed
  a page refresh ([element-web#472](https://github.com/element-hq/element-web/issues/472)).
- **Invariant:**
  - The Invited→Joined transition discards any cached "timeline start" markers
    and starts a fresh linked chunk from the join sync's `prev_batch`.
  - Back-pagination stops only on `m.room.create` or an empty `end`.
  - UTDs before our join are rendered as "history not shared" (a distinct type),
    never as a boundary.
- **Regression test:**
  1. tuwunel: nio creates a room with `history_visibility=shared` (and separately
     an encrypted room with keys shared on invite), sends 30 messages, invites
     Fabric, and sends 10 more.
  2. Fabric accepts. Assert Fabric can paginate back to all 40 messages
     (decrypting where keys were shared).
  3. Kick and rejoin variant: Fabric still sees history up to the kick.

## M11. Bulk membership operations partially fail under rate limits, silently

- **Severity:** major, occasional. **ARCHITECTURAL** (needs a durable job model).
- **Symptom:**
  - "Leave space and all rooms" fails part-way ([element-web#18789](https://github.com/element-hq/element-web/issues/18789)) or leaves
    DMs too ([element-android#5720](https://github.com/element-hq/element-android/pull/5720), [element-android#5609](https://github.com/element-hq/element-android/issues/5609),
    [element-x-android#5496](https://github.com/element-hq/element-x-android/issues/5496)).
  - It's too easy to leave every room of a private space ([element-web#18592](https://github.com/element-hq/element-web/issues/18592)),
    and "leave some rooms" doesn't recurse ([element-web#20949](https://github.com/element-hq/element-web/issues/20949)).
  - "Ban everywhere" leaves the user unbanned in some rooms with the error
    swallowed ([element-web#22638](https://github.com/element-hq/element-web/issues/22638)).
  - Adding rooms to a space is not retried after 429 ([element-web#16891](https://github.com/element-hq/element-web/issues/16891)).
  - Community-to-space migration hit rate limits ([element-web#19252](https://github.com/element-hq/element-web/issues/19252),
    [element-web#19362](https://github.com/element-hq/element-web/issues/19362)).
  - Private-space creation fails with `M_LIMIT_EXCEEDED` ([element-web#23620](https://github.com/element-hq/element-web/issues/23620)).
  - A join rate limit leaves an empty room behind after createRoom
    ([synapse#8309](https://github.com/element-hq/synapse/issues/8309)).
- **Root cause:** bulk actions were loops of independent HTTP calls in UI code,
  with no persistence, no per-item status, no `retry_after_ms` handling and no
  resumption.
- **Invariant:**
  - Bulk operations are persisted jobs, each holding the list of items and the
    status of each.
  - They are executed by the global request scheduler (honouring 429
    `retry_after_ms`), resume after restart, and end with a user-visible
    per-item report.
  - Destructive bulk jobs exclude DMs unless explicitly selected.
- **Regression test:**
  1. tuwunel with a low rate limit (configure `rc_*`-equivalent or front with a
     proxy that returns 429 every third call with `retry_after_ms=500`). Fabric
     leaves a space with 30 rooms and 2 DMs.
  2. Assert all 30 rooms are left, both DMs remain joined, and no request was sent
     sooner than `retry_after_ms`.
  3. Kill Fabric half-way. On restart the job completes.

## M12. Invites rendered or notified with blank or stale metadata; spam invites

- **Severity:** major, frequent. Local, but requires an explicit invite data
  model.
- **Symptom:**
  - Blank push notifications and blank room profiles for new invites
    ([element-x-ios#3256](https://github.com/element-hq/element-x-ios/issues/3256)).
  - `invite_room_state` not shown ([element-web#7229](https://github.com/element-hq/element-web/issues/7229)).
  - Invited members missing names and avatars ([matrix-rust-sdk#3277](https://github.com/matrix-org/matrix-rust-sdk/issues/3277)).
  - `RoomInfo` creation aborted when the inviter's member event was missing
    ([matrix-rust-sdk#3348](https://github.com/matrix-org/matrix-rust-sdk/pull/3348)).
  - Accepting from a notification doesn't work ([element-x-ios#1626](https://github.com/element-hq/element-x-ios/issues/1626)), and
    neither does rejecting ([element-x-android#4768](https://github.com/element-hq/element-x-android/issues/4768)).
  - Invites not notified ([element-web#31759](https://github.com/element-hq/element-web/issues/31759)).
  - Invites to empty rooms can't be accepted or rejected
    ([hydrogen-web#791](https://github.com/element-hq/hydrogen-web/issues/791)).
  - Spam invites were used for harassment, with no report or block-all option
    ([element-meta#2486](https://github.com/element-hq/element-meta/issues/2486)), and invites from ignored users still delivered
    ([synapse#17729](https://github.com/element-hq/synapse/pull/17729)).
  - Old spam invites keep rising to the top ([element-x-ios#3198](https://github.com/element-hq/element-x-ios/issues/3198)) and new
    invites sort below old rooms ([element-x-ios#4916](https://github.com/element-hq/element-x-ios/issues/4916)) (see the room-list
    report).
- **Root cause:** invites were represented as half-rooms reusing joined-room code
  paths that expect full state.
- **Invariant:**
  - `Invite` is its own type built from stripped state (name, avatar, canonical
    alias, encryption, join rules, the inviter's member event, and the invite
    timestamp), with fallbacks that never yield an empty string.
  - Invites from ignored users or servers are dropped client-side.
  - Invite actions (accept, decline, decline and ignore, report) work offline as
    queued operations.
- **Regression test:**
  1. tuwunel: nio invites Fabric to an encrypted named room. The background
     notification path renders the room name and inviter display name.
  2. Fabric ignores nio2, and nio2 invites Fabric. No notification and no list
     entry.
  3. A room with no name or members besides the inviter renders as "<inviter
     display name>" with working accept and decline.

## M13. Large-room membership is slow (N+1 store reads, per-member FFI, unvirtualized lists)

- **Severity:** major (performance), frequent in big rooms. **ARCHITECTURAL** (data
  access pattern).
- **Symptom:**
  - The member list takes 7-12 s (Element X), or never loads, in Matrix HQ
    ([element-x-ios#1239](https://github.com/element-hq/element-x-ios/issues/1239), [element-x-ios#1360](https://github.com/element-hq/element-x-ios/issues/1360),
    [element-x-android#851](https://github.com/element-hq/element-x-android/issues/851)).
  - `/members` takes over 30 s on matrix.org ([synapse#16872](https://github.com/element-hq/synapse/issues/16872)).
  - Joining a large room spins the CPU ([element-web#7163](https://github.com/element-hq/element-web/issues/7163)) or freezes Chrome
    for tens of seconds ([element-web#1969](https://github.com/element-hq/element-web/issues/1969), [element-web#779](https://github.com/element-hq/element-web/issues/779), 2016).
  - Invite dialog search is terrible on big accounts ([element-web#3713](https://github.com/element-hq/element-web/issues/3713)).
  - Listener leaks on membership events ([element-web#10456](https://github.com/element-hq/element-web/issues/10456)).
- **Root cause:** `Room.members` did 4-5 store lookups per member (member event,
  presence, profile, display-name ambiguity), which came to about 10 s for 10k
  members ([matrix-rust-sdk#1979](https://github.com/matrix-org/matrix-rust-sdk/issues/1979)). Fixed by batching
  ([matrix-rust-sdk#2021](https://github.com/matrix-org/matrix-rust-sdk/pull/2021), [matrix-rust-sdk#2523](https://github.com/matrix-org/matrix-rust-sdk/pull/2523)) and by Element X Android
  avoiding many FFI calls ([element-x-android#2322](https://github.com/element-hq/element-x-android/pull/2322)). Further improvement is
  still open ([matrix-rust-sdk#3116](https://github.com/matrix-org/matrix-rust-sdk/issues/3116)).
- **Invariant:**
  - Member lists are produced by one SQL query returning plain value structs
    (user ID, display name, avatar, membership, power level, disambiguation flag
    precomputed on write).
  - The UI uses a virtualized table, with search via an indexed column.
  - Opening the member list of a 10k-member room renders its first screen in
    under 200 ms from local data.
- **Regression test:** seed tuwunel with a room of 10,000 members (admin API or
  scripted registrations). Fabric loads members. Assert the first page is
  visible in under 200 ms after `/members` completes, with total store queries at
  most 3. Repeat with an incremental sync adding 100 joins: list update in under
  16 ms per frame.

## M14. Homeserver implementation variance (Synapse vs Conduit/tuwunel vs the sliding-sync proxy) breaks membership assumptions

- **Severity:** major for Fabric specifically, because tests run against tuwunel
  (Conduit family). **ARCHITECTURAL** (must code to the spec, not to Synapse).
- **Symptom:**
  - Rooms move to "archived" because Conduit omits your own member event under
    lazy-loading ([element-web#22565](https://github.com/element-hq/element-web/issues/22565)).
  - UTDs from incremental lazy-loading on Conduit ([element-web#27285](https://github.com/element-hq/element-web/issues/27285)).
  - Leave broken on Conduit ([element-x-ios#1122](https://github.com/element-hq/element-x-ios/issues/1122)).
  - Missing avatars or names when scrolling up on Conduit ([element-web#21034](https://github.com/element-hq/element-web/issues/21034)).
  - Timeline reloads incorrectly on Conduit ([element-x-android#1086](https://github.com/element-hq/element-x-android/issues/1086)).
  - Clients depended on Synapse fabricating leave events ([element-web#16931](https://github.com/element-hq/element-web/issues/16931)).
  - Accepting an invite to an empty room needed a dedicated integration test in
    2026 ([matrix-rust-sdk#6687](https://github.com/matrix-org/matrix-rust-sdk/pull/6687)).
- **Invariant:**
  - Fabric's sync processing must be correct for any spec-compliant server.
  - Lazy-loading may apply to incremental syncs, our own member event may be
    absent (fetch it), and leave echoes may never come (see M3).
  - The test matrix runs the membership suite on tuwunel with lazy-loading
    enabled for every sync.
- **Regression test:** run all M1-M12 tests on tuwunel with
  `lazy_load_members=true` in the filter for every sync, and add a proxy mode that
  removes our own `m.room.member` from `state` and `timeline` when not changed.
  Fabric must classify the room as joined and send correctly.
