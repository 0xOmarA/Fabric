# Fabric architecture 20: data-core

Status: subsystem design, builds on `00-backbone.md` (binding). Owner: data-core
(DC). Targets owned (backbone 1.1): `FabricJSON`, `FabricSQLite`, `FabricCore`,
`FabricProtocol` (except `Crypto/`), `FabricStore`, `FabricWork`, `FabricSync`,
`FabricSearch`, `FabricTestHarness` (core), `FabricBench`, `scripts/lint.sh`
(`scripts/test.sh` is ES's, backbone 10.1, ES 6.1 O1).

Scope: storage and the data core (schema, transactions, projections, durable
intents, migrations, bounded growth, the DC half of identity-plus-store), the
sync engine, the timeline model, relations and aggregations, rooms and
membership, the room list, receipts and unread counts, the send pipeline,
shared server documents, and search.

Everything here is derived from `docs/REQUIREMENTS.md`,
`docs/research/FAILURE-MODES.md`, the domain reports, the Matrix v1.19 source,
tuwunel's source and the experiments of section 0. Element and its SDKs appear
only as evidence of what failed.

Round-two revision (2026-10-03): the breaks of `attacks/round2/` assigned to
data-core are fixed in place (decisions in
`attacks/round2/RESOLUTION-data-core.md`). The main changes: stream batches
always land in `main` (7.3), a quarantined room delta becomes a gap (6.9),
oversized room deltas apply in bounded state parts (6.4), unknown senders are
resolved on demand (9.3), search orders by message time and scopes by room
inside FTS5 (14), eviction leaves no unbounded residue (16), unknown command
kinds wait in the inbox (5.6), and frozen request bytes are never rewritten
(12.7).

Round-three revision (2026-10-03): the breaks of `attacks/round3/` assigned to
data-core are fixed in place (decisions in
`attacks/round3/RESOLUTION-data-core.md`), preferring removal to new special
cases. The main changes: a quarantined delta's gap is bounded by the
response's `next_batch` and its own receipts and account data are applied at
once (6.9, 11.1); repair no longer touches the timeline, so no stale page is
ever spliced at the live end (6.9, 7.3); a merged gap keeps the older gap's ID
and the notification gap fill finds its work through its own intent ID (7.3,
7.4); spill files are scratch whose readers refetch when they are missing
(6.3, 6.5, 6.9, 16); a yield cancels a request that has received no byte and
finishes one that is receiving bytes (6.3); a long poll repeated after a
first-byte timeout stays a long poll (6.3); state parts are bounded by bytes
and carry their own crypto membership work (6.4); intent rows carry a payload
version (5.6); an encrypted send waits for a writable custody mirror before it
freezes (12.4); per-sender lookups ask for `format=event` (9.3).

Contents

0. Facts verified for this document
1. Components
2. Storage engine
3. Schema
4. Projections
5. The durable intent engine
6. Sync engine
7. Timeline model
8. Relations and aggregations
9. Rooms, membership, invites, spaces, DMs
10. Room list and summaries
11. Receipts and unread counts
12. Send pipeline
13. Shared server documents
14. Search
15. Identity and store as one unit (DC side)
16. Bounded growth and compaction
17. Performance budgets
18. Failure-mode defenses
19. Spec coverage
20. Test strategy
21. Interfaces with other subsystems
22. Backbone issues

---

## 0. Facts verified for this document

Experiments live in `.tools/experiments/data-core/` (throwaway). "Source"
means `.tools/src/tuwunel` at v1.9.3.

| # | Fact | How verified | Consequence |
|---|------|--------------|-------------|
| D1 | A `/sync` without `since` returns pending to-device events but deletes none; tuwunel deletes to-device rows only for `count <= since` of the request (`remove_to_device_events(user, device, since)`). A later no-`since` request returns the same events again. | `tuwunel/probe.py` steps 1-2; source `api/client/sync/v3.rs` | Room snapshot chunks fetched with `/sync` without `since` acknowledge nothing (6.5). Only a request carrying `since` acknowledges. |
| D2 | `filter.room.rooms = [R]` restricts every room section of an initial sync to R; `rooms = []` returns no rooms; to-device, account data and device lists are not room-filtered. | `probe.py` 1-2; source `filter.room.matches` on join, leave, invite, knock | A bootstrap chunk of up to 25 rooms names them (6.5). On Synapse the filter restricts the answer, not the work: every joined room is computed first (6.5 "One request, not pages"). |
| D3 | `use_state_after=true` yields `state_after` and no `state` on tuwunel, also for type-filtered initial syncs. If tuwunel fails to load the after-boundary it silently falls back per room to legacy `state` (`StateAfter::Off`). | `probe.py` 1, 3; source `compute_join_state_changes` | Each room of one response may carry either field; ingestion decides per room (6.6). |
| D4 | Incremental limited timelines carry `prev_batch` equal to the first event's stream position; `/messages` bounds are exclusive (`pdus_rev(until)` exclusive), so paginating back from `prev_batch` returns only older events (no overlap). | `probe.py` 4-5; source `pdus.rs` | Contiguity at a gap is proven by the spec's token semantics or by overlap, never by `limited` alone (7.3). |
| D5 | `/messages?dir=b&from=<prev_batch>&to=<since of the gappy sync>` returns exactly the events of the gap (2 events), with an `end`; the follow-up from that `end` with the same `to` returns an empty chunk without `end`. | `probe.py` 5, 5b | Gap closure by "empty chunk, no `end`, `to`-bounded" is observable on tuwunel and is the spec's own recipe (Syncing, `_index.md` 3398-3410). |
| D6 | tuwunel disables lazy loading in encrypted rooms (`lazy_loading_enabled = encrypted_room == false && ...`); with `state_after` the incremental delta keeps changed members not in the witness; with legacy `state` the delta drops member events other than the syncing user's and witnessed senders. | source `gather_user_metadata`, `lazy_filter` | Fabric cannot rely on either: member completeness is tracked per room and becomes partial on any gap (9.3). |
| D7 | The lazy-loading witness is per (user, device, room, member) and is shared by `/sync`, `/messages` and `/context`; an initial sync resets it for each returned room. `/messages` returns the *current* member events of chunk senders in `state`. | source `service/rooms/lazy_loading`, `api/client/message.rs` | Member events seen through pagination are stored as display knowledge, never as current state (3.3 `member_profile_seen`). App and agent share one device, hence one witness, which is consistent with one shared store. |
| D8 | Default timeline limit is 10, maximum 100 (`.min(100)`); `client_sync_timeout_min` defaults to 5,000 ms, so `timeout=0` can still wait 5 s on an idle stream. | source `load_join_timeline`, `config/mod.rs` | Fabric requests `limit` 20 (6.2); the harness sets `client_sync_timeout_min = 0`. |
| D9 | A syntactically invalid `since` is parsed as `0` and answered with 200 (a delta from the beginning), not an error. | `probe.py` 7; source `since.parse().unwrap_or(0)` | Continuity loss is not always signalled by an error; Fabric never sends a token it did not receive and treats server rejection and store rollback as the triggers (6.8). |
| D10 | Own events carry `unsigned.transaction_id` in sync for the sending device's user (`remove_transaction_id_unless_sender`). | `probe.py` 6 | Remote-echo matching by transaction ID works, but Fabric matches by event ID first (12.6). |
| D11 | `creation_content` keys are preserved in `m.room.create` (the backbone's `app.fabric.idempotency_key` survives); tuwunel creates room version 12 by default. | `probe.py` 8 | `createRoom` verification of 4.5 is implementable; v12 creator rules are exercised by default (9.7). |
| D12 | `/members?at=<next_batch>` answers 200 on tuwunel. | `probe.py` 9 | Member completeness fetch uses the stored sync token as `at` (9.3). |
| D13 | Simplified sliding sync (MSC4186) extensions are sticky per connection and gated by `enabled`; the to-device extension deletes to-device rows up to its own `since` or the connection position. | source `api/client/sync/v5.rs`, `v5/extensions*.rs` | One more reason sliding sync is not used: a second protocol with its own acknowledging path (6.1). |
| D14 | FTS5 `contentless_delete=1, detail=none, tokenize='ascii'` with 200,000 rows of 60 ten-character tokens: insert 17.7 µs/row, 27 MB (about 135 B/row), 3-term AND query 0.3 ms, first page by `rowid DESC` 0.3 ms, deleting 1,000 rows 5.5 ms. | `fts.c` | The blind index of 14.3 meets the 100 ms first-page budget with a large margin. |
| D15 | FTS5 `integrity-check` reports a flipped byte in a shadow page as `SQLITE_CORRUPT_VTAB` (267); `PRAGMA quick_check` does not see it. `'rebuild'` is refused on contentless tables; `'delete-all'` works and the table is usable afterwards. Shadow tables cannot be written directly (defensive mode is on by default). | `ftscorrupt.c`, `schema.c` | Search damage is detected by FTS5's own check, classified as `corruptProjection`, repaired by `delete-all` plus re-indexing from the event store (14.8). Corruption tests turn defensive mode off on a connection of their own and rewrite one shadow block with an `UPDATE`, so FTS5 reads the damaged bytes a flipped byte in the file would give it (CR-W13-51). |
| D16 | `trigram remove_diacritics 1` matches "cafe" in "Café Société", "部屋は" in Japanese text, "привет" in "ПРИВЕТ мир", "c++" in "C++20"; `unicode61 remove_diacritics 2` with `prefix='1 2'` answers `so*`. | `fts.c` | Room and people search use both built-in tokenizers (14.6). |
| D17 | `HMAC<SHA256>` over a 1 to 3 byte token costs about 1.4 µs including allocation; `folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)` costs about 1.4 µs per message and gives identical output under `tr_TR`. | `hmac/main.swift` | Blind tokens cost about 100 µs per typical message, done outside transactions or within a per-transaction cap (14.4). Folding is locale-independent (Law 24). |
| D18 | `BLOB` keys of 8 big-endian bytes plus optional fraction bytes sort as designed in a `STRICT, WITHOUT ROWID` table; a partial unique index rejects a second slot for one event; `CHECK ((kind = 1) = (ev IS NOT NULL))` rejects mismatched rows; `auto_vacuum=INCREMENTAL` and `journal_size_limit` apply at creation; the window query plan is `SEARCH ... USING PRIMARY KEY (seq=? AND k>?)`. | `schema.c` | The order-key and uniqueness design of 7.1 is enforced by the database. |
| D19 | The spec allows `prev_batch` and `next_batch` of `/sync` as `from` and `to` of `/messages`, recommends closing a gap with `from=<since>&to=<prev_batch>`, and states that `/sync` orders by arrival while other APIs may order topologically, so clients de-duplicate by event ID. | `data/api/client-server/message_pagination.yaml`, `_index.md` Syncing | The merge algorithm of 7.3 never moves a stored event and de-duplicates by event ID. |
| D20 | The most recent valid replacement is selected by `origin_server_ts`, then the lexicographically largest event ID (`event_replacements.md` 197-202). Edits are valid only with the same sender, type, no `state_key`, and an original that is not itself an edit. | spec source | Edit selection uses `origin_server_ts` as the spec mandates; it only ranks one sender's own edits (8.3). All uses of `origin_server_ts` in an ordering decision are listed under Law 14 (18.2). |
| D21 | tuwunel serialises the `/sync` body in ruma's field order: `next_batch`, `rooms`, `presence`, `account_data`, `to_device`, `device_lists`, key counts; the room section precedes every head section. | round-two attack R3, ruma `sync_events/v3.rs` | The stream reader indexes the body before applying, so head sections apply first whatever the byte order (6.4, backbone 2.1). |
| D22 | A room joined inside the sync window is not `incremental` for tuwunel (`calculate_state_changes`): its state is the complete state, and with lazy loading off every member event is kept. An incremental response with lazy loading off carries only `state_added(since, horizon)`: member events of timeline senders whose membership did not change are never sent. | round-two attack R4, `.tools/src/tuwunel/src/api/client/sync/v3.rs` 1262-1300, 2207-2340 | A join can deliver tens of thousands of member events in one room delta (bounded state parts, 6.4); senders of never-complete rooms are resolved on demand (9.3). |
| D23 | On a contentless `detail=none` FTS5 table, `bm25()` returns 0.0 for every row; a room-scoped query driven by account-wide candidates in `rowid DESC` order probes `search_doc` once per candidate (240,000 probes, 67 ms warm at 400,000 rows), while the same query account-wide with `LIMIT 30` takes 0.2 ms. | round-two attack R1, R2, `.tools/experiments/attack-perf-r2/scoped.py` | Search has no relevance order; the room is a blind token inside the FTS5 match, and the FTS5 rowid is a time-ordered document key (14.3, 14.5). |
| D24 | Spec deduction (`sync.yaml` `state`, `state_after`): state in a sync response is "updates between `since` and the timeline", or all state when `since` is absent or `full_state` is set. A state block that contains the room's `m.room.create` event is therefore complete: either the server sent full state, or the room was created after `since`, in which case every state event of the room happened after `since` and is in the block. With legacy `state` (no `state_after`, 6.10) the room's state events up to the timeline are in the block and those of the timeline follow it, so a create event in the timeline makes the block plus the replayed timeline complete in the same way (W13.1's `spec-minimum` sweep, BB CR-W13-3). Complete means complete as of the block's position: tuwunel's `createRoom` appends its events one at a time (create, the creator's join, power levels, join rules, history visibility, then `initial_state`, name, topic, invites) and its `/sync` takes no room lock (`.tools/src/tuwunel/src/api/client/room/create.rs`, `sync/v3.rs`), so the creator's block can be cut before `initial_state`. | spec source, tuwunel source | A join whose state block, or whose legacy block's timeline, carries `m.room.create` needs no `GET /state` refresh (9.1). A block cut before `initial_state` of a room the account's own creation is still making with `m.room.encryption` there confirms nothing about the room's encryption (9.4). |

---

## 1. Components

### 1.1 Targets and their main types

| Target | Responsibility in this design | Principal types (sketched in later sections) |
|--------|-------------------------------|-----------------------------------------------|
| `FabricJSON` | Tape parser, `JSONView`, `RawJSON`, `JSONValue`, canonical JSON, typed-throws decoding, `Decoded<T>` (backbone 8). | `JSONDocument`, `JSONView`, `RawJSON`, `JSONDecodable`, `Decoded` |
| `FabricSQLite` | The only SQLite C API user: `Connection`, `Statement`, binding, stepping, result-code mapping to `SQLiteResult`, serial executors. | `Connection`, `PreparedStatement`, `SQLiteCode` |
| `FabricCore` | Identifiers, uncertainty enums, failure classes, time sources, log facade, `LaunchRole` and `LaunchArgumentError` (the role dispatch of backbone 1.4.1, which PN calls) (backbone). DC adds `OrderKey`, `ContinuityEpoch`, `MembershipEpoch`, `RoomEpoch`. | `OrderKey` (7.1) |
| `FabricProtocol` | Event model: envelopes per location, content types with open enums, room versions (redaction, power levels, creator rules), relations, sync wire models, push-rule data model. | `TimelineEvent`, `StrippedStateEvent`, `EventContent`, `RoomVersionRules`, `SyncResponseView` |
| `FabricStore` | Engine of backbone 2-3: file layout, schema modules, migrations, `FencedWriter`, `ReaderPool`, projection registry, `ChangeFeed`, sealing codec, command inbox, interning tables. | `SchemaModule`, `MigrationStep`, `StoreStatement`, `SealedColumn` |
| `FabricWork` | Intent engine, command importer, lanes, dependencies, verification, resume, deferred jobs (backbone 4). | `IntentEngine`, `CommandImporter`, `DeferredJob`, `JobChunk` |
| `FabricSync` | Sync engine, normaliser, ingest, room state, timeline, pagination, relations, membership, summaries, room list, receipts and unread, send intents, shared-document editor, repair; implements `RoomFactsSource` and `PushContextSource`. | `SyncEngine`, `Normalizer`, `RoomIngest`, `TimelineMerge`, `PaginationController`, `RoomRepair`, repositories |
| `FabricSearch` | Search index projection, tokenizer, coverage, back-fill job, query engine, room and people search. | `SearchTokenizer`, `SearchIndexProjection`, `SearchQueryEngine` |
| `FabricTestHarness` | tuwunel, nio, vodozemac, aiortc peers; fault proxy; port reservation (20). | `TuwunelInstance`, `NioPeer`, `FaultProxy`, `ProxyProfile` |
| `FabricBench` | Release-mode benchmarks of 17's rows for the release report (CR-W13-26). | `BenchScenario` |

### 1.2 Runtime components of one account (owner process)

All of these are children of `AccountRuntime` (PN) and exist only while the
process owns the account (backbone 3.4), except the repositories, which any
process builds over its `ReaderPool`.

| Component | Isolation | Inputs | Outputs |
|-----------|-----------|--------|---------|
| `SyncEngine` (`SupervisedLoop`) | actor | stored position, filter spec, `RequestSender` | `FetchedSync` into the pipeline; `SyncHealth` |
| Sync pipeline (`parse`, `normalize`, `prepare`) | `@concurrent` functions | `FetchedSync`, reader snapshot | `PreparedBatch` |
| `BatchApplier` | runs inside `FencedWriter.write` | `PreparedBatch` | one commit (backbone 2.2) |
| `IntentEngine`, `CommandImporter` (FabricWork) | actors | inbox, intent table, change feed | remote steps, recorded outcomes |
| `PaginationController` | actor, one per account, per-room state | gap rows, view demands, notification gap-fill intents | `.pagination(_, purpose)` commits |
| `BootstrapJob`, `SearchBackfillJob`, `RedecryptionChunk` consumer, `CompactionJob`, `ProjectionAuditJob`, migration jobs | deferred jobs (FabricWork) | work marks | `.job` commits |
| `EventLoader` (by-ID fetch) | actor | missing related events | stored events, negative cache rows |
| `EphemeralState` (typing, presence) | actor holding latest-value maps | sync ephemeral sections | coalesced publications, never persisted |
| Repositories (`RoomListRepository`, `TimelineRepository`, `MemberRepository`, `SearchRepository`, `OutgoingRepository`, ...) | `Sendable` structs over `ReaderPool` | reader snapshots | value pages |

### 1.3 Target boundaries inside DC

`FabricSync` and `FabricSearch` are both level 5 (backbone 1.1) and do not
import each other. They meet only in the store: `FabricSearch` declares its
own read statements over `sync` module tables (`event`, `event_effective`,
`room_summary`, `room_member`), and the `search` schema module records the
`sync` module version it was written against, so `StatementPlanTests` (2.2)
fail when a `sync` migration breaks them. Search requests history back-fill by
writing `job_mark(job = searchBackfill, item = room)`, which FabricSync's
`gapPrefetch` job drains (14.7). Both register their projections and jobs with
`AccountRuntime` (PN), which runs them in the same transactions.

### 1.4 Data flow summary

```
/sync (classic, since = stored token) ─▶ parse ─▶ normalize ─▶ prepare ─▶ FencedWriter.write(.syncBatch)
                                                                               │  CAS position
bootstrap chunks (/sync, no since, room-filtered) ─▶ parse ─▶ normalize ─▶ write(.job(bootstrap))   (no position)
/messages, /context, /relations, /event ─▶ parse ─▶ write(.pagination)           (no position)
commands (inbox) ─▶ CommandImporter ─▶ write(.commandImport) ─▶ IntentEngine ─▶ remote steps ─▶ write(.intent)
                                                                               │
                         every write: primary rows ─▶ projections by stage ─▶ commit ─▶ ChangeFeed
```

---
## 2. Storage engine

### 2.1 Connections and pragmas

Every Fabric database is opened by `FabricStore.StoreFile.open(_:role:)`. The
settings below are applied on every connection before any statement, never
changed afterwards, and checked by a store probe test.

| Setting | Writer connection | Reader connections | Why |
|---------|-------------------|--------------------|-----|
| `journal_mode` | `WAL` | `WAL` | Readers in any process see a consistent snapshot while the owner writes (backbone F5). |
| `synchronous`, `fullfsync`, `checkpoint_fullfsync` | by the file's `StoreDurability` (backbone 2.4): account store, inbox, registry `FULL`, `1`, `1`; `agent.sqlite`, `ui.sqlite` `NORMAL`, `0`, `1` | n/a | Power-safe where a power cut could lose crypto state, acknowledged data or commands; crash-safe elsewhere (F3, F4, attack R1-P7). `checkpoint_fullfsync` stays `1` everywhere: on macOS a checkpoint flushed with plain `fsync()` can be overtaken by the WAL restart and tear the b-tree on power loss, so a crash-safe file may lose its last commits but is never corrupted; the cost is one full flush per checkpoint, not per commit (attack R2-INTEGRITY-05). A file that is corrupt anyway follows its `CorruptionPolicy` (backbone 2.4, 5.2). |
| `busy_timeout` | 5,000 ms (writer); 0 ms on checkpoint connections (the background checkpointer's and the compaction job's) | 1,000 ms | A fenced writer never meets another writer; `busy` on its `BEGIN IMMEDIATE` is a fault signal; a busy checkpoint is `checkpointDeferred` (backbone 5.2). |
| `foreign_keys` | `OFF` | `OFF` | Referential integrity is a property of the write API and the projection audit (BB-A9); per-row FK checks cost 10 to 30% on ingest and turn server duplicates into aborts. |
| `query_only` | `0` | `1` | Readers cannot write (F5). |
| `SQLITE_DBCONFIG_DQS_DML`, `_DQS_DDL` | `0` | `0` | Double-quoted literals are errors (C7, F7). |
| `SQLITE_DBCONFIG_DEFENSIVE` | `1` (default, D15) | `1` | Shadow tables and the schema cannot be corrupted through SQL. |
| `trusted_schema` | `0` | `0` | No functions with side effects from schema. |
| `cache_size` | app 32 MB, agent 4 MB, host 8 MB (the test host behaving as the agent: the agent's 4 MB) | app 16 MB each, agent 2 MB (one reader; the test host behaving as the agent likewise), host 4 MB (two readers) | Agent footprint under 40 MB (backbone 9.1); `FabricHost` in the agent role stands in for the agent in BB-A22 and PN-S28c, so it opens its stores with the agent's sizes (CR-W6-5). |
| `mmap_size` | app 256 MB, agent 0 | app 256 MB, agent 0 | mmap pages count against the agent's footprint. |
| `temp_store` | `MEMORY` | `MEMORY` | No temp files in the account directory. |
| `journal_size_limit` | 64 MB | n/a | The writer truncates a log file larger than this when it restarts the log after a complete checkpoint, so the file stays bounded (16). |
| `auto_vacuum` | `INCREMENTAL`, set at creation before the first table (D18) | n/a | Free pages returned in maintenance chunks (16). |
| `secure_delete` | `ON` (and on the checkpoint connections) | n/a | A removal leaves no copy of what it removed in the file: SQLite zeroes the bytes a delete or update frees, in the page and on the pages it frees (16 "Removals leave the disk"). `FAST` leaves freed overflow pages, every row over about 4 KiB, as they were. A file attached to a writer takes the setting at `ATTACH`. |
| `wal_autocheckpoint` | 0 | n/a | A commit never checkpoints, so no transaction pays for one (17, Law 11). The writer's WAL hook reports the log's frames after each commit to the file's `BackgroundCheckpointer`, which runs one `PRAGMA wal_checkpoint(PASSIVE)` on its own connection (`busy_timeout = 0`, its own queue) between transactions once the log holds 4,000 frames (16 MiB of 4 KiB pages: one `F_FULLFSYNC` per 16 MiB written, a quarter of `journal_size_limit`, headroom for the frames committed while a pass runs or a short reader pins the log). `PASSIVE` never waits for or blocks the writer or a reader; the writer restarts the log at its next transaction once a pass copied every frame. `TRUNCATE` runs on a separate connection with `busy_timeout = 0` in compaction and is deferred when any reader (in any process) holds the WAL (16, attack R1-IC-13). |
| `recursive_triggers` | no triggers exist | | Every derived value is a Swift projection (backbone 2.3); a lint rule rejects `CREATE TRIGGER` in schema modules. |

### 2.2 Statements

Each schema module declares its statements as cases of a module enum. A
connection prepares a statement on first use and keeps it for the
connection's life; there is no runtime SQL string construction. Bindings and
row decoding are typed.

```swift
/// A statement of one schema module, prepared once per connection and cached by case.
package protocol StoreStatement: Sendable, Hashable {
    /// Parameters, bound by position in declaration order.
    associatedtype Bindings: SQLBindable
    /// The SQL text, a compile-time constant.
    var sql: StaticString { get }
    /// The schema module that owns the tables this statement touches.
    var module: SchemaModuleID { get }
}

/// A statement that returns rows of one decoded type.
package protocol StoreQuery: StoreStatement {
    /// The decoded row.
    associatedtype Row: SQLRowDecodable & Sendable
}

/// Values that bind to statement parameters without going through strings.
package protocol SQLBindable: Sendable {
    /// Binds self starting at the given parameter index, returning the next index.
    func bind(to statement: inout BindingCursor) throws(StoreFailure)
}

/// Rows decoded column by column; an unknown persisted enum code is `corruptRow`, never a default.
package protocol SQLRowDecodable {
    /// Decodes the current row.
    init(row: borrowing RowCursor) throws(StoreFailure)
}

/// An enum persisted as an integer code; decoding an unknown code throws `corruptRow`.
package protocol PersistedCode: RawRepresentable, Sendable where RawValue == Int64 {}
```

`scripts/lint.sh` adds rule L11: every `sql:` literal in `Sources/` is
prepared against a freshly migrated store by `StatementPlanTests`, which also
runs `EXPLAIN QUERY PLAN` on statements tagged `hot` and fails on any `SCAN`
of a table listed in `scripts/large-tables.txt` (`event`, `timeline_item`,
`room_state`, `receipt`, `event_relation`, `search_doc`, `room_member`).

### 2.3 Result codes

`FabricSQLite` maps every result code exactly once (backbone 5.2). Additions
specific to this design:

| SQLite result | `StoreFailure` | Note |
|---------------|----------------|------|
| `SQLITE_CORRUPT_VTAB` (267) from a statement on an FTS5 table | `corruptProjection(.searchIndex)` | D15. Search degrades; nothing else does. |
| `SQLITE_CORRUPT`, `SQLITE_NOTADB`, `SQLITE_CORRUPT_INDEX` on any other table | `corrupt` | Backbone policy: read-only salvage. |
| `SQLITE_CONSTRAINT_*` during ingest | `constraint(name)` | Ingestion writes are upserts by natural identity (6.4), so a constraint failure is a Fabric bug; the room savepoint rolls back and the room is quarantined (backbone 2.7). |
| AES-GCM authentication failure of a sealed column | `corruptRow(location)` | The row renders as a placeholder; never read as absent. |

### 2.4 Sealed columns

`FabricStore.SealingCodec` seals with AES-GCM (CryptoKit) under the account's
sealing key from `SealingKeyProvider` (EI). Associated data is
`module | table | column | row key bytes`, so a sealed value cannot be moved to
another row. Sealed in DC's modules: `outgoing.content`, `search_doc.text`,
`room_summary.preview_text` for encrypted rooms, `quarantine.raw` for
encrypted rooms, `shared_document_pending.patch`, intent payloads (backbone
4.2). Decrypted event payloads are EI's rows (`e2ee` module), sealed by the
same codec and read through `DecryptedPayloadReader` (21.2). Not sealed: raw
JSON of events from unencrypted rooms and all room state (both are visible to
the homeserver; the settings pane states that they rely on FileVault).

### 2.5 Interning

Identifiers are stored once per store (backbone 8.5) in `core` tables
(`room_ref`, `user_ref`, `event_ref`, section 3.1). Every other table refers to
`*_nid` integers. Interning is an upsert inside the transaction that first
needs the identifier; `ByteIdentified` equality matches SQLite's `BINARY`
collation, so the text column's `UNIQUE` constraint is byte-exact.

### 2.6 Schema modules and migrations

```swift
/// A versioned set of tables owned by one subsystem (backbone 3.8).
package protocol SchemaModule: Sendable {
    /// Stable identifier persisted in `schema_module.module`.
    static var id: SchemaModuleID { get }
    /// The version this build creates and writes.
    static var currentVersion: SchemaVersion { get }
    /// The lowest build allowed to read this module's tables at `currentVersion`.
    static var minReaderBuild: BuildNumber { get }
    /// DDL for a new store at `currentVersion`.
    static var creation: [StaticString] { get }
    /// One step per version, `steps[n]` migrating from version n + 1 to n + 2.
    static var steps: [MigrationStep] { get }
}

/// One transactional schema step: its SQLite steps do not grow with the store's events (17); 100 ms on a
/// 100,000-event store is a reported target.
package struct MigrationStep: Sendable {
    /// The version this step starts from.
    package let from: SchemaVersion
    /// DDL and small DML run in one fenced transaction together with the version update.
    package let statements: [StaticString]
    /// Whether a data transform too large for one step follows, run after the first frame as a resumable job.
    package let followUp: MigrationFollowUp
}

/// What follows a schema step.
package enum MigrationFollowUp: Sendable, Equatable {
    /// The step is complete in itself.
    case schemaOnly
    /// A resumable data job runs after the first frame.
    case dataJob(DataMigrationJobID)
}
```

Rules:

| Rule | Mechanism |
|------|-----------|
| Only the owner migrates | Migrations run through a `FencedWriter`, so they require a consumed `OwnershipLease` (backbone 3.2). The agent of an older build fails acquisition with `schemaTooNew`. |
| One step per transaction | `BEGIN IMMEDIATE`, fence check, step statements, `UPDATE schema_module SET version = from + 1`, `COMMIT`. A kill between steps resumes at the next step; a step is idempotent because its version check is inside its transaction. |
| Known versions only | A module version above `currentVersion` or `min_reader_build` above this build makes the module read-only for this build (backbone 3.8). A version below the first step this build knows (a store from a build older than the oldest supported) is `schemaTooOld`, shown as "update path unavailable" with key export; never wiped. |
| Data transforms after the first frame | `MigrationFollowUp.dataJob` jobs are deferred jobs (FabricWork) with a progress row in `migration_job(job_id, cursor BLOB, processed, total)`. They are `anyOwner` (one policy, attack R2-INTEGRITY-14): an account that only the agent serves for weeks must not run new code on half-migrated data indefinitely, and a chunk is bounded by a count: each `DataMigration` transforms at most the items it declares per chunk after the stored cursor (`migrateChunk(after:in:)`), so a chunk's rows and its transaction stay within the agent's cache sizes of 2.1 whatever the store's size, and the agent's footprint budget holds. The count is what gates (`AgentRuntimeHooksTests/theAgentRunsARegisteredMigrationInChunksOfTenToItsSingleFinish`: one chunk per transaction, 10, 10 and the last 5 of 25 items; `MigrationResumeTests/dataMigrationHaltedInAndAfterEveryChunkEqualsUninterrupted`: a crash world halted in and after every chunk resumes to the uninterrupted rows); 50 ms per chunk is a reported target (17). Each `DataMigrationJobID` declares a `DataJobReadiness` (below). Until a job finishes, repositories that depend on it report `DataMigrationState.inProgress(fraction)` and serve what exists. |
| Readiness of consumers during a data job | `DataJobReadiness.consumersCorrectMeanwhile`: every reader of the affected rows decodes both the old and the new representation, so its results are correct at every chunk boundary; the only value allowed for a job whose rows the notification path reads (ledger inputs, `PushContextSource`, `LedgerReadModel`, `ReadPosition`, counts). `DataJobReadiness.consumersWait(Set<RepositoryArea>)`: the listed repositories report `inProgress` and are not on the notification path. A test drives the ledger suite at every chunk boundary of each released data job's fixture (`notificationPathCorrectAtEveryMigrationChunk`). |
| Readers of an older schema | The app opens readers immediately. If any module is older than the build (an update just happened), repositories wait for the owner's schema steps (typically one step, each one transaction whose steps do not grow with the store's events but for the two units 17 names; 100 ms per step is a reported target) and the startup state reports `migrating(step:of:)`; data jobs never block the first frame. |
| Fixtures | `Tests/FabricStoreTests/Fixtures/<module>-v<n>.sqlite` exists for every released version of every module; CI migrates each to head, runs the projection audit and compares sampled content (C7, C24). |
| Standard SQL | Every statement is prepared under DQS-off and defensive mode by `StatementPlanTests` (C7). |

### 2.7 Store open and the first frame (DC side of the startup state machine)

The startup state machine is PN's (backbone 10.1); DC provides these steps and
their typed outcomes:

| Step | DC operation | Outcome type | Target (reported) |
|------|--------------|--------------|--------|
| 1 | `StoreFile.openReaders(account)` | `StoreOpenOutcome`: `.readable(StoreIdentity, SchemaState)`, `.missing`, `.readOnly(SchemaVersion)`, `.corrupt`, `.sealingKeyUnavailable(Unavailability)` | 10 ms |
| 2 | `RoomListRepository.firstPage(limit: 60)`: one indexed query on `room_list_entry` joined with `room_summary` and `room_unread` (10.6) | `Versioned<RoomListPage>` | 5 ms query, 350 ms first frame (backbone) |
| 3 | `LeaseAcquirer.acquire` (PN decides when) then `Migrator.runPendingSteps(writer:)` | `MigrationOutcome`: `.upToDate`, `.migrated(steps:)`, `.failed(StoreFailure)` | 100 ms per step |
| 4 | Owner components start: sync engine, intent engine, jobs | | after first frame |

The times are release-report targets (17, backbone Law 22); counts protect them: step 2's query runs the same
SQLite steps at 100, 1,000 and 10,000 rooms (`RoomListVolumeTests/firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms`),
and each schema step of step 3 runs steps that do not grow with the store's events but for the two units 17 names
(`FixtureMigrationTests/everyFixtureMigratesInUnitsWhoseStepsDoNotGrowWithTheEvents`). Step 1 is report only: it
opens the files and sets the pragmas of 2.1, a fixed amount of work that no count of Fabric's bounds further.

A store that cannot be opened is a typed failure with a recovery screen; no
code path falls back to an in-memory store (C81).

### 2.8 The search file's sealed pages (`SealedPageVFS`)

The search file, `search.sqlite` beside an account's store (search engine options 4.1, 4.3), holds message text and a
plaintext FTS5 index. It is opened only through `SealedPageVFS` (FabricSQLite), a SQLite file layer that seals every
page with AES-GCM before it reaches the disk and opens it again when it is read. A copy of the files shows no message
text, no word and no page content. It does show: the database file's size; in a copy of the WAL, each frame's page
number, which frames end a commit, the database size at each commit and how often the log has restarted; and, between
two copies, which pages changed (a changed page has a new nonce, an unchanged one the same bytes). Section 2.8.6 says
what a WAL copy taken while the file is open adds.

This section is the layer's design; the schema, the writer, the reader and the move are 3.6's and search engine options
4.3 to 4.6's. It answers the review of 2026-11-16 (`review-sealed-pages:docs/research/search-sealed-pages-review.md`);
2.8.13 lists each finding and where it is answered. Facts marked *measured* come from logging shims over the system
SQLite 3.54.0 (`PRAGMA compile_options`: `TEMP_STORE=1`, `USE_URI`, `DEFAULT_WAL_SYNCHRONOUS=1`,
`MAX_MMAP_SIZE=1073741824`) run on 2026-11-16, or from the review's own runs; the tests of 2.8.12 hold each of them.

**The attacker.** Someone with copies of the files (a backup, a disk image, another user of the Mac, a program that can
read files but not the Keychain), possibly several copies taken at different times, possibly able to change bytes,
plant files and links in the account folder and put files back. Not defended: anyone who can read the sealing key's
Keychain item or runs as the person on the unlocked Mac.

#### 2.8.1 Page layout and the file's settings

- Page size 4096, fixed. The database reserves 28 bytes at the end of every page (`SQLITE_FCNTL_RESERVE_BYTES`, set
  on the empty file before its first page is written, the mechanism of SQLite's own `ext/misc/cksumvfs.c`).
- On disk, page n is `ciphertext (4068) ‖ nonce (12) ‖ tag (16)`. The whole page is sealed, page 1 included.
- The layer refuses to seal a page 1 whose header does not say page size 4096 and 28 reserved bytes, and refuses a
  page 1 that opens with other values, so a file created without the reserve fails at its first write.
- `auto_vacuum = INCREMENTAL` from creation (finding 7). Free pages are given back by `PRAGMA
  search.incremental_vacuum(n)` in bounded chunks, as the store does (2.1); *measured*: it opens no journal and no
  temporary file in WAL. **`VACUUM` is never run on the search file**: with `temp_store = MEMORY` its work database is
  the whole file in plaintext on the heap (2.35 GB at 5 million messages). `VACUUM INTO` is not usable either: its
  output is in rollback mode (*measured*: header bytes 18 and 19 are 1) and switching it to WAL saves page 1 in a
  journal, which the layer refuses. Compaction is therefore incremental, never a copy.
- Creation: on the empty file, in this order, `page_size = 4096`, the 28 reserved bytes, `journal_mode = MEMORY`,
  `auto_vacuum = INCREMENTAL`, `journal_mode = WAL`. *Measured*: with the default journal, setting `auto_vacuum` and
  then WAL writes page 1 as a page record into `search.sqlite-journal`; with the journal in memory no journal file is
  ever opened. A crash during creation leaves a file with at most a torn page 1, which does not open; the owner then
  creates the file again under a new salt (2.8.3).

#### 2.8.2 The cipher, and what was considered instead

AES-256-GCM from CryptoKit: authenticated, so a changed byte fails instead of decrypting to other data; hardware AES on
Apple silicon (1.05 µs to open a page, search engine options 3.4); the primitive of the store's sealed columns (2.4); a
system framework.

- **The system SQLite's own codec** (`CODEC=see-cccrypt`, `HAS_CODEC_RESTRICTED`): `sqlite3_key` is not in the SDK's
  `sqlite3.h`, and a bit flipped at byte 2000 of page 2 read back without any error (*measured*). Refused.
- **SQLCipher, SQLite3 Multiple Ciphers, SEE**: each needs a SQLite of its own in place of the system's, for every
  store in the process (two SQLite libraries share no locks). Safer than this layer on findings 1 to 3, and a decision
  for another day (the lead, 2026-11-16).
- **ChaCha20-Poly1305**: the same 96-bit nonce limit, no hardware gain. **AES-GCM-SIV, XAES-256-GCM**: not in CryptoKit.

#### 2.8.3 The key: per account, per generation, per file

`PageKey` (FabricSQLite) is the 32-byte key of exactly one file:
`HKDF-SHA256(account sealing key, info: "fabric.derived-key.search-pages.v1" ‖ generation (4 bytes, big-endian) ‖
salt (16 bytes))`, derived by `SealingCodec` (`DerivedKeyPurpose.searchPages(generation:salt:)`), the one file that
touches the sealing key's bytes. The salt is 16 random bytes drawn each time a search file is created (a first
creation, a rebuild after damage, the new file of a key change) and kept beside the generation in the account store's
`search_state` (finding 8). So every file has its own key: two files never share one, whatever a restore of the
account store does to the generation number, and every write count (2.8.4) is a count per key by construction.

`PageKey` is unloggable (an empty mirror), its bytes stay in CryptoKit's `SymmetricKey`, and the layer holds it from
`register` until `forget`. The WAL checksum mask has its own key, derived from the page key (2.8.6).

#### 2.8.4 The nonce, the count and the limit

Every sealed page write draws a fresh 96-bit nonce from the system's generator (`AES.GCM.Nonce()`); a page sealed into
a WAL frame and again at the checkpoint is two writes. Two pages under the same key and nonce give away the XOR of
their plaintexts and GCM's authentication subkey. Among q random 96-bit nonces the chance of any repeat is below
q²/2^97: 2^-35 at 2^31, 2^-33 at 2^32 (the NIST SP 800-38D cap for random nonces).

At the measured rates (1.3 to 1.6 million sealed writes per million messages built), a heavy account of 5 million
messages writes about 112 million pages a year (2^26.7: ten rebuilds, live indexing, incremental compaction), 2^31
after about 19 years. Since each file has its own key (2.8.3) and a rebuild makes a new file, the count of one key is
far lower than that; the limit is there for faults such as a loop of writes.

**A counter in the file was considered and refused.** It must never repeat, and three ordinary events repeat it: a
power cut that loses the counter's update while a page sealed with it survives; an older copy put back (Time
Machine), after which every write repeats nonces a later copy holds; several writers (the writer and the checkpoint
connection, the app and its background part). Random nonces have none of these failure modes; their limit is a count.

**The count and the limit (the lead's point a).** The layer counts each file's sealed writes in memory, exactly
(`SealedPageVFS.work(file:)`). The owner registers the file with the count it stored (`sealedBefore`; a later registration under the same key keeps the registration and its work and raises the total to that count when it is higher, never lowering it), adds the
layer's count to `search_meta` (`sealedWrites`) in the transaction after each checkpoint, and so loses at most one
checkpoint's writes (8,000) to a crash. The layer applies the budget itself, with the stored count as its start:
- at 2^31 (`keyChangeAt`) the file's `writeState` is `keyChangeDue`, and the owner starts a key change (2.8.9);
- at 3 × 2^30 (`refusedAt`) the layer refuses every further sealed write, the checkpoint's included, with
  `SQLITE_IOERR_WRITE`, and `writeState` is `exhausted`. Reads go on. The writer checks `writeState` before each
  search transaction and stops writing the search side (keeping its outbox rows), so the store's own transactions do
  not fail with it; search then says it is rebuilding, never fails silently. A key change that cannot run (no disk
  space, a crash loop) leaves the file in that state: answering from what it holds, refusing to pass the limit.
- The thresholds can be given at registration (`SealedWriteBudget`), so a test injects a limit of 1,000.

#### 2.8.5 Associated data

`"fabric.search-pages.v1" ‖ generation (4 bytes) ‖ role (1 byte: 1 database file, 2 WAL frame) ‖ page number (4
bytes)`. The page number comes from the page's offset in the database file, and from the frame header in the WAL (the
header of the same write, or the header the layer remembered or read for that frame, 2.8.6). So a page opens only at
its own number, in its own file kind, under its own generation; another account's or another file's page does not
open at all (another key, 2.8.3). The only page that still opens is the same page of an older copy of the same file
(2.8.7).

#### 2.8.6 Every file, and how SQLite's writes meet the layer

Connections that attach the search file open their own main database through the layer too, as a pass-through for the
store's files, with `SQLITE_OPEN_NOFOLLOW` and the folder's path resolved, so every file such a connection opens
passes the layer. The layer opens only what is registered and refuses everything else (`SQLITE_CANTOPEN`, counted).
The layer's base is the process's default VFS when it is first installed: `fabric-test` in a test process (installed
first, so the power-loss tests see every write the layer makes), `unix` otherwise.

**Identity, not names (finding 1).** SQLite's `xFullPathname` follows links, so a link at `search.sqlite` to the
store would hand the layer the store's own path. The layer decides by the file itself:
- `register` refuses a sealed path that is a symbolic link or not a regular file;
- every open of a sealed file (database, WAL) checks with `lstat` that the name is no link and the file has one link
  (`st_nlink == 1`), and the open of the main file checks the same of its `-wal` and `-shm` names when they exist;
- every open of a registered pass-through file is refused when its device and inode are those of a registered sealed
  file;
- the connection opens with `SQLITE_OPEN_NOFOLLOW`, which `ATTACH` inherits, so a link anywhere in the path fails.
A link to the store, a link outside the folder and a hard link to the store are each refused, the store unchanged.

| File | What happens | Proof (2.8.12) |
|---|---|---|
| `search.sqlite` | every page sealed; its open checks page 1 before SQLite reads anything (2.8.7) | no plaintext; damage; identity |
| `search.sqlite-wal` | header clear (magic, page size, checkpoint sequence, salts, its own checksum over those); frame headers keep page number, commit size and salts; checksum words masked; pages sealed | no plaintext; mask; power loss |
| `search.sqlite-shm` | SQLite's WAL index: frame and page numbers, counts, salts and the running checksum of the last frame; no page content. Deleted at the last clean close, because the layer answers `SQLITE_FCNTL_PERSIST_WAL` with 0 for the sealed file (finding 3; Apple's SQLite keeps both by default, *measured* by the review) | no `-shm` after a clean close |
| `search.sqlite-journal` | **never** (finding 2). Creation uses an in-memory journal (2.8.1); `xAccess` answers that it does not exist; `xOpen` is refused; a journal found beside the sealed file at its open is deleted and counted, never read. SQLite checks for a hot journal before it opens the WAL, so a planted journal would otherwise be played back into the file and sealed with the real key | planted hot journal |
| super-journal | made only when one transaction writes two rollback-journal files; with both files in WAL never (*measured*); refused | the pair test |
| statement journals, temporary databases and journals, transient databases | nameless opens: refused; `temp_store = MEMORY` keeps them in memory, checked at attach | temporary files test |
| `VACUUM INTO`, a backup to another path, any unregistered file | refused | refusal test |
| memory-mapped reads | the sealed file is never mapped (`xFetch` answers "no mapping", `SQLITE_FCNTL_MMAP_SIZE` held at 0); the store's own files keep their mapping, forwarded unchanged (finding 11) | `mmap_size` test |

**The WAL checksum mask (the lead's point b).** SQLite's frame checksum is a running Fletcher-style sum over the frame
header's first 8 bytes and the page as SQLite wrote it, the plaintext; it is affine in the data words modulo 2^32. The
layer stores, in the frame header's bytes 16 to 23, `c ⊕ m` where
- `c` is SQLite's two checksum words as SQLite wrote them (big-endian),
- `m = HMAC-SHA256(K_mask, n)[0..<8]`,
- `K_mask = HKDF-SHA256(page key, info: "fabric.search-pages.checksum-mask.v1", 32 bytes)`, a key used for nothing
  else,
- `n` is the 12-byte nonce of that frame's sealed page, which is in the page's reserved bytes;
and removes `m` when SQLite reads the words. Why it cannot be used to test guesses: HMAC-SHA256 under a secret key is a
pseudorandom function, and its input `n` never repeats under the key (the bound of 2.8.4), so every `m` is a fresh
uniformly random value to anyone without the key, and `c ⊕ m` is uniformly distributed whatever the page holds: a
one-time pad on 64 bits. The layer keeps every mask single-use: a frame whose header or page is written again gets a
new nonce and its page is sealed again, so two different checksums are never masked with the same `m`. There is no
precedent for this in SQLite's own extensions: `cksumvfs` adds checksums, it hides none.

What remains (finding 3, restated). The chain starts from the WAL header's own checksum, which is in clear and
computable from the header; the `-shm` holds the unmasked value of the last frame. A copy of `-wal` and `-shm` taken
together, while the file is open or after an unclean exit, therefore gives 64 bits of a known affine function of every
frame since the last restart of the log. It can confirm a guess at a short commit whose pages are otherwise nearly
known, such as the rewrite of the recent-searches page after a search (a name searched for, among a list of names); it
cannot read the index. After a clean close neither file exists. Closing it entirely needs the WAL checksums taken over
ciphertext, which only a patched SQLite does (SQLite3 Multiple Ciphers carries such a patch); a file layer cannot.

**How SQLite's WAL writes meet the layer (finding 10).** The layer does not depend on how this build groups a frame:
- a whole frame in one write (Apple's 3.54.0, *measured*): the page is sealed with a fresh nonce, the checksum masked;
- a header alone at a frame whose page on disk does not open (stock SQLite writes the header first,
  `walWriteOneFrame`): the layer draws the nonce now, masks the header with it, remembers it for that frame, and seals
  the page with it when the page arrives;
- a header alone at a frame whose page on disk opens (`walRewriteChecksums`): the page is opened, sealed again under a
  fresh nonce, and the whole frame written;
- a page alone at a frame without a remembered nonce (an in-place overwrite after a cache spill, `iReCksum`): the
  header is read from disk and unmasked, the page sealed under a fresh nonce, and the whole frame written;
- anything else touching part of a page or of a header: refused. The layer reports
  `SQLITE_IOCAP_POWERSAFE_OVERWRITE` for the sealed file, so SQLite never pads or splits a frame at the sync point.

#### 2.8.7 What damage does, and opens that fail closed

**Fail closed (finding 4).** A trial open is not free: under a wrong key every frame fails in recovery, SQLite takes the
log as empty and, at the last close, truncates or deletes it, losing every commit since the last checkpoint
(*measured* by the review). So:
- the open of the sealed main file reads page 1 (or, while the database file has no pages, the first frame of the
  WAL) and opens it under the registered key **inside `xOpen`**, before SQLite reaches recovery; if it does not open,
  the open is refused (`SQLITE_CANTOPEN`) and the authentication failure counted;
- after any authentication failure outside recovery, and after that first-frame check failed, the registration
  refuses every write, truncate and sync of the database file and its WAL, and the deletion of the WAL, until it is
  forgotten: a wrong key can neither read nor change anything;
- the owner's trial of generations reads page 1 itself (`SearchFileKeyChange.key(of:among:)`) and never opens the file
  through SQLite to try a key.

**A torn page 1.** A power cut during a checkpoint can tear page 1 in the database file while the WAL still holds it
whole (the WAL is truncated only after the database file's sync). Plain SQLite survives that, because the only part of
page 1 it reads from the database file is the header at open, whose fields (page size, reserved bytes, WAL) never
change; a sealed page is all or nothing. So when page 1 in the database file does not open, the layer takes the newest
copy of page 1 in the WAL that opens under the key (frames read while they carry the WAL header's salts): for the
opening check, for the header read, and for `key(of:among:)`. A wrong key opens neither copy. Found by the power-loss
test of 2.8.12 on 2026-11-16, before the fallback existed.

| Damage | Database file | WAL |
|---|---|---|
| Wrong key, generation or salt | the open is refused; nothing read, nothing changed | not reached |
| A changed bit, a page swapped with another page or with a page of another file | that page's read fails with `SQLITE_IOERR_DATA` and the file is closed to writes | recovery (whole-frame reads) ends the log there, as SQLite does for any bad frame: an older prefix of commits, counted. A read of the page alone of a frame recovery accepted fails with `SQLITE_IOERR_DATA`, never zeros, so a checkpoint never copies a page it could not open |
| Truncated | a page only partly there (a length not a multiple of 4096): `SQLITE_IOERR_DATA`. A page wholly past the end reads as zeros with `SQLITE_IOERR_SHORT_READ`, as SQLite reads it from any file (in WAL mode it reads pages below its size that lie past the file's end and no frame holds, for example when `auto_vacuum` relocates a new root page); a file cut at a page boundary then meets zero pages where SQLite expects content and fails as corrupt | lost frames are lost commits |
| A planted journal or link | refused, journal deleted (2.8.6) | |
| Single pages, a WAL or the whole file from an older copy of the same file | **not defended** | **not defended** |

**What an old page or WAL put back can do (finding 6, in the review's words).** A whole file put back at a consistent
moment answers from older contents. Single pages, or an older `-wal` against a newer database file, give a mix of page
versions that never existed together. Most mixes fail as corrupt. Some read as valid: a `search_record` leaf from before
a redaction beside a current `search_meta` page, so the outbox has nothing to redo and `appliedCommit` says nothing is
missing; FTS5 postings of one time with records of another, so a message is found by words it no longer contains, or a
deleted record is found again. A person could be shown the text of a message its sender redacted, or of a
conversation they forgot or left, in a result snippet or through MCP; it is the account's own past content, never
anyone else's. The layer cannot tell an old page from the current one (both sealed under the same key at the same
position), and macOS offers apps no monotonic counter a copy cannot restore. **The layer guarantees only that every
page it returns was written by this account's key into this file at this position. Correctness of what is shown is the
reader's**: before a hit is shown or returned it checks the account store (the event still there, not redacted, at this
content version, in a conversation still joined and not forgotten), and the store keeps the search file's last
`appliedCommit` as it saw it and compares the two at every open; a mismatch rebuilds. The lead gave this to the reader
and the writer.

#### 2.8.8 What is in memory in the clear (finding 12)

Every page SQLite reads sits opened in that connection's page cache (`cache_size` of the `search` schema, kept small by
search-store-v3) until it is evicted or the connection closes; so do the statement journals and sorts that
`temp_store = MEMORY` keeps in memory, FTS5's pending tokens of a transaction, and the backup API's pages during a key
change. CryptoKit returns each opened page in a new buffer and seals from a copy; neither is zeroed, and CryptoKit
offers no way to decrypt into the caller's buffer. The layer zeroes the arrays it owns after each call, which narrows
nothing that matters, and says no more than that. The page key and mask key stay in memory from `register` to
`forget`. Swap and sleep images are FileVault's. Freed pages: this SQLite defaults to `secure_delete = FAST`
(*measured* by the review: 2), so freed page content is zeroed when it shares a page write anyway.

#### 2.8.9 Key change (finding 5)

A key change never rewrites a file in place. It builds a whole new file under a new generation and a new salt and swaps
the two:

1. The writer pauses the search side and keeps every outbox row from before the copy until step 6; nothing writes the
   current file from here on.
2. The account store records `pending: generation g + 1, salt s'` in a transaction.
3. The writer's connection takes the current file exclusively: `PRAGMA search.locking_mode = EXCLUSIVE` and a write
   transaction. *Measured*: the write fails with `SQLITE_BUSY` while any other connection, in this process or another
   (the background part's), has the file open. The change stops there and is tried again later; it never proceeds on
   an assumption.
4. On that connection, the backup API copies `search` into `search.sqlite.next`, opened through the layer under
   `(g + 1, s')`, in one step (`sqlite3_backup_step(-1)`, a snapshot nothing else can change, step 3); `.next` is
   checkpointed (`TRUNCATE`) and closed. SQLite deletes its WAL and `-shm` at that last close (2.8.6).
5. The connection detaches the current file; SQLite deletes its WAL and `-shm` at that last close. The layer refuses
   the rename while either file exists, then renames `search.sqlite.next` over `search.sqlite` and syncs the folder.
6. The account store records `generation g + 1, salt s'`, clears `pending`, and the writer resumes; the kept outbox
   rows are re-applied.

On every open, the owner decides the file with `SearchFileKeyChange.settle`: it reads page 1 of `search.sqlite` and of
`search.sqlite.next` (never through SQLite, 2.8.7) and tries the stored, the pending and the previous `(generation,
salt)`. The newest that opens wins. A `.next` wins only when it was closed cleanly (no `-wal` or `-shm` of its own, so
its one backup commit is wholly in its database file) and nothing holds `search.sqlite` (no `-wal` or `-shm` beside
it); it is then renamed into place first (step 5). A `.next` that does not win is deleted. So a store that recorded step 6 while the rename was lost still finds the complete `.next`. At every
instant each file on disk is wholly under one key. The test world gives the rename, the deletions and the folder sync
I/O ordinals of their own, and the power-loss model loses a rename that no folder sync covered, so the cut test
reaches every one of them.

The store's side of both moves is `SearchFileGenerations` (FabricSearch), one store transaction each:
- **Throwing a file away** (`startNew`), the one way for a damaged file (code 8202), a file no candidate key opens and
  a mismatch of `appliedCommit` at open: a generation one past every recorded one and a new salt; the pending and
  previous files, `moved`, `buildCursor` and `appliedCommit` cleared, so the new file is moved again. Then the files go
  (`SearchFileKeyChange.discard`: the file and any `.next`, with their WAL, `-shm` and journal, registrations
  forgotten), and the next attach creates the new file. A crash between the two leaves files no recorded key opens,
  which the next open throws away the same way.
- **A key change** (`beginKeyChange` at step 2, `promote` once `settle` renamed `.next` into place): the old file
  becomes the previous one; `moved`, which names the moved file by its salt, follows the copy when it named the old
  file; `buildCursor` and the move's rows inside the file stay true, since the copy holds every page.

#### 2.8.10 The search file's commits and the store's (finding 9)

The search file is attached to the store's connections and written in the same SQLite transaction; in WAL mode each
file is atomic, the pair is not (no super-journal is made). SQLite's commit runs file by file, the store (schema 0)
first, with its sync under `synchronous = FULL`, before the search file's frames are written. So the layer guarantees,
for any crash or power cut: each file holds a prefix of its own commits and passes both integrity checks, and the
search file's prefix never goes past the store's.

It does not guarantee that a failed `COMMIT` changed nothing. If the search file's half fails after the store's half is
on disk (`SQLITE_FULL`, an I/O error, the layer's refusal at the write limit), `COMMIT` returns the error and the
store's half stays committed (the review, from `vdbeCommit` and `sqlite3WalUndo`; not reproduced here). The writer
must treat a failed commit of a transaction that wrote both schemas as "store side unknown": reread and continue, never
redo its effects from memory. That and its test are the writer's (the lead's decision).

#### 2.8.11 Interface

```swift
// FabricSQLite
package struct PageKey: Sendable, CustomReflectable { package let generation: UInt32 }   // unloggable
package struct SealedWriteBudget: Sendable { package let keyChangeAt: UInt64; package let refusedAt: UInt64 }
package enum SealedPageVFS {
    package static let name: String                                        // "fabric-sealed"
    package static func register(file: URL, key: PageKey, sealedBefore: UInt64, budget: SealedWriteBudget) throws
    package static func registerClear(file: URL) throws                    // a store file passed through
    package static func forget(file: URL)
    package static func work(file: URL) -> SealedPageWork?                 // sealed, opened, reads, writes, failures, refusals
    package static func writeState(file: URL) -> SealedWriteState?         // withinBudget, keyChangeDue, exhausted
}
extension SQLiteFileSystem { case sealedPages }                            // the layer over the default VFS
// FabricStore
package enum DerivedKeyPurpose { case searchPages(generation: UInt32, salt: SearchFileSalt) /* … */ }
extension PageKey { package init?(_ key: DerivedKey) }                     // nil unless derived for searchPages
package struct SearchFileAttachment   // registers, opens with NOFOLLOW on the layer, attaches as `search`, creates (2.8.1)
                                      //   with SearchFileModule.creationSettings, attachedCreation and user_version
package enum SearchFileKeyChange      // build, swap, key(of:among:), settle, discard (2.8.9)
// FabricSearch
package enum SearchFileGenerations    // current, pending, previous, startNew, beginKeyChange, promote (2.8.9)
```

`ConnectionOpener` takes an optional `SearchFileAttachment`; with one, the connection opens on `sealedPages`, and its
debug check accepts `fabric-sealed` when the layer's base is `fabric-test`. Until search-store-v3 passes one, no store
connection changes.

#### 2.8.12 Proof

`FabricStoreTests/SealedPage*`; each test with the mistake it is there for.

| Test | Fails on |
|---|---|
| no plaintext: heavy writing, a checkpoint, an FTS5 rebuild, more writing left in the log, a reader open; every file in the folder searched raw for every word and record text; after a clean close no `-wal` and no `-shm` | any page, frame, journal or temporary file in clear; a WAL or `-shm` kept (finding 3) |
| identity: `search.sqlite` as a link to the store, as a link outside the folder, as a hard link to the store, and a link at `-shm` | the plaintext index written into the store (finding 1) |
| planted hot journal: a valid journal with page 1 and another page beside a sealed file with an empty WAL | a journal read or played back (finding 2; deliberate mistake: journal reads forwarded) |
| wrong key, wrong generation, wrong salt, each opened and closed over uncheckpointed commits, then the right key: the same rows | a trial open that loses the log (finding 4) |
| truncation at every page boundary and inside every page; a bit flipped in every page | a damaged page returning rows |
| a page swapped with another page, with another file's page, with a WAL frame's page | associated data without page number, role or generation (deliberate mistake 2) |
| every nonce in the database file and the WAL after heavy writing, all distinct | a fixed or resetting nonce (deliberate mistake 1) |
| the checksum mask recomputed from the documented construction for every frame | a checksum in clear (deliberate mistake 6) |
| a damaged frame: recovery ends the log there; a page read alone fails; a checkpoint refuses | zeros for a page read alone (deliberate mistake 5) |
| power loss: every call of a transaction and its checkpoint, imaged as a process kill leaves it and under five power-loss models; and with `cache_size = 2` and rewrites after a spill; and with every frame arriving as header then page | a torn or misordered frame, a wrong mask after recovery, a torn page 1 (finding 10, 2.8.7) |
| the attached pair under the same model: store prefix ⊇ search prefix, no super-journal | the order of the two commits |
| key change cut at every call, the rename, the deletions and the folder sync: one key opens the file chosen by `choose`, all rows; refused while another connection holds the file | a window under no key or two; a change beside another connection (finding 5) |
| injected limit of 1,000: `keyChangeDue`, then refusal at the limit with reads going on, then a key change resets the count | a layer that passes the limit |
| incremental compaction in chunks: pages freed and sealed per chunk bounded; no journal, no temporary file | a compaction that builds the file in memory (finding 7) |
| temporary files: sorts, temporary tables and large updates pass with `MEMORY`, are refused with `FILE`; `VACUUM INTO` refused | temporary search data on disk |
| `mmap_size` 256 MB: the sealed file read through the layer | mapped reads of sealed bytes |
| pass-through: the store's calls, bytes and counted work equal with and without the layer, with the search file attached too | a pass-through that changes the store (the lead's condition) |
| counted cost per page: one seal per page written, one open and one read per page read, none from the cache | a later change that makes it slower |
| two connections and a checkpoint connection through `ConnectionOpener` | state kept per connection |
| the page key per generation and salt, from the sealing key | a generation or salt left out of the derivation |

Deliberate mistakes, each reverted after it fails its test: 1 a fixed nonce; 2 the page number dropped from the
associated data; 3 the journal handled as an ordinary file (answered present, opened, not deleted); 4 an unsealed page
inside a larger WAL write; 5 zeros returned for a page read alone; 6 the checksum left unmasked; 7 the identity checks
and `SQLITE_OPEN_NOFOLLOW` removed; 8 the opening check removed.

Three defences overlap, and the tests are built so that each mistake meets a case only its own defence stops: the
attach's layout check (28 reserved bytes, `auto_vacuum = INCREMENTAL`, WAL) refuses a link to a non-empty store and an
emptied file before SQLite reads further, and the opening check refuses a wrong key wherever page 1 exists. So the link
test includes a hard link, made after registration, to a store that is still empty, and the wrong-key test includes a
database file emptied to 0 bytes under a full log, attached by a plain `ATTACH`.

Not proven here, and whose:
- the reader's check of hits against the store, and a page-level rollback with a current `appliedCommit` (finding 6):
  the reader and the writer;
- a failed `COMMIT` with the store side committed (finding 9) and outbox rows kept through a key change: the writer;
- the stored count short by at most one checkpoint's writes after a kill: search-store-v3, which owns `search_meta`;
- the app and its background part as two processes taking turns: the background part does not open the search file
  yet; the lock of step 3 is SQLite's own, which works across processes, and the test holds it against a second
  connection;
- that `F_FULLFSYNC` and the folder sync reach the medium (DC 20.3's trust boundary); 2.8.9's `choose` is there so a
  lost rename does not matter;
- SQLite builds other than 3.54.0; the layer no longer depends on how a build groups a frame (2.8.6), and the
  header-then-page run exercises the stock order.

## 3. Schema

All tables are `STRICT`. `NULL` appears only where the Swift side is an
`Optional` whose absence is certain (backbone 0.2); each such column says so.
Enum columns are `PersistedCode` integers with the codes listed in comments.

### 3.1 Module `core` (FabricStore): additions to backbone 3.2

```sql
CREATE TABLE room_ref  (room_nid  INTEGER PRIMARY KEY, room_id  TEXT NOT NULL UNIQUE) STRICT;
CREATE TABLE user_ref  (user_nid  INTEGER PRIMARY KEY, user_id  TEXT NOT NULL UNIQUE) STRICT;
CREATE TABLE event_ref (
  event_nid INTEGER PRIMARY KEY,
  event_id  TEXT    NOT NULL UNIQUE,
  room_nid  INTEGER NOT NULL            -- the container room the event was received in (6.4)
) STRICT;

CREATE TABLE store_identity (
  id            INTEGER PRIMARY KEY CHECK (id = 1),
  user_nid      INTEGER NOT NULL,       -- bound for life (Law 10)
  device_id     TEXT    NOT NULL,
  created_build INTEGER NOT NULL
) STRICT;

CREATE TABLE migration_job (
  job_id     TEXT    PRIMARY KEY,       -- DataMigrationJobID
  cursor     BLOB    NOT NULL,          -- resumption point, job-defined encoding
  processed  INTEGER NOT NULL,
  total      INTEGER NOT NULL           -- estimate fixed when the job starts
) STRICT, WITHOUT ROWID;
```

`quarantine` and `quarantine_item` (backbone 3.2) are keyed by scope: one
`quarantine` row per quarantined room and one `quarantine_item` per key (6.9),
so they are bounded by the room's keys however often it faults; no cap deletes
rows of a room that has not been repaired (attack R2-INTEGRITY-02).

### 3.2 Module `sync` (FabricSync): position, rooms, state, membership

```sql
CREATE TABLE sync_position (
  id                INTEGER PRIMARY KEY CHECK (id = 1),
  stream_phase      INTEGER NOT NULL,   -- StreamPhase: 1 awaitingSkeleton, 2 streaming
  token             TEXT,               -- SyncToken; present iff streaming
  continuity_epoch  INTEGER NOT NULL,   -- +1 on every continuity loss (6.8)
  filter_digest     BLOB    NOT NULL,   -- SHA-256 of the delivery-relevant filter fields (6.2)
  received_boot     BLOB,               -- boot session of the receipt of the response that wrote token (6.3 step 4)
  received_ns       INTEGER,            -- the machine's continuous clock since boot at that receipt
  CHECK ((stream_phase = 2) = (token IS NOT NULL)),
  CHECK ((received_boot IS NULL) = (received_ns IS NULL)),
  CHECK (received_boot IS NULL OR token IS NOT NULL)
) STRICT;

CREATE TABLE room_meta (
  room_nid               INTEGER PRIMARY KEY,
  own_membership         INTEGER NOT NULL,  -- OwnMembership: 1 joined, 2 invited, 3 knocked, 4 left, 5 banned, 6 outsider
  membership_epoch       INTEGER NOT NULL,  -- +1 on each transition into joined, invited or knocked (9.1)
  room_epoch             INTEGER NOT NULL,  -- backbone 6.3; +1 on repair, membership epoch change, continuity loss
  live_state             INTEGER NOT NULL,  -- LiveState: 1 sealed, 2 continuous
  live_epoch             INTEGER,           -- ContinuityEpoch; present iff continuous
  state_coverage         INTEGER NOT NULL,  -- StateCoverage: 1 summaryTypes, 2 full, 3 stale
  state_stale_reason     INTEGER,           -- StaleReason: 1 epochChanged, 2 continuityLost, 3 repairing, 4 applyingParts (6.4),
                                            --   5 laggingStateAfter (6.10); present iff stale
  state_coverage_commit  INTEGER NOT NULL,
  member_coverage        INTEGER NOT NULL,  -- MemberCoverage: 1 partial, 2 complete
  member_coverage_commit INTEGER NOT NULL,  -- commit that established the current value
  member_partial_reason  INTEGER,           -- UnknownReason code; present iff partial
  bootstrap              INTEGER NOT NULL,  -- RoomBootstrap: 1 notNeeded, 2 pending, 3 done
  last_stream_commit     INTEGER NOT NULL,  -- last commit in which the sync stream touched this room (starvation check)
  live_gap_seq           INTEGER NOT NULL,  -- +1 whenever a gap is inserted at the main sequence's live end (8.5)
  CHECK ((live_state = 2) = (live_epoch IS NOT NULL)),
  CHECK ((state_coverage = 3) = (state_stale_reason IS NOT NULL)),
  CHECK ((member_coverage = 1) = (member_partial_reason IS NOT NULL))
) STRICT;

CREATE TABLE held_room (                 -- a room the list holds after a removal or a ban (10.5, CR-W3-14)
  room_nid      INTEGER PRIMARY KEY,
  kind          INTEGER NOT NULL,         -- HeldKind: 1 removed, 2 banned
  sender_nid    INTEGER NOT NULL,         -- who removed or banned the user (or lifted the ban)
  reason        TEXT,                     -- present iff the membership event states a string reason
  held_commit   INTEGER NOT NULL
) STRICT;

CREATE TABLE redacted_relation (         -- what a redacted event's relation was (8.2; sync v15)
  event_nid     INTEGER PRIMARY KEY,
  raw_rel_type  TEXT    NOT NULL          -- m.annotation, m.replace or m.reference, as sent
) STRICT;  -- written by RedactionCascade when it applies the redaction, while the bytes still carry m.relates_to; primary data

CREATE TABLE refused_knock (             -- a refusal of the account's request to join (9.1; sync v9)
  room_nid        INTEGER PRIMARY KEY,
  refused_commit  INTEGER NOT NULL
) STRICT;  -- written when a leave another user sent over a knock is applied; the room's next own-membership transition deletes it

CREATE TABLE room_parts_coverage (       -- a room's member coverage from before the first state part of a stream delta (6.4 step 5a)
  room_nid               INTEGER PRIMARY KEY,
  member_coverage        INTEGER NOT NULL,  -- MemberCoverage
  member_coverage_commit INTEGER NOT NULL,
  member_partial_reason  INTEGER,           -- UnknownReason code; present iff partial
  CHECK ((member_coverage = 1) = (member_partial_reason IS NOT NULL))
) STRICT;  -- pending state of the stored position: every sync_position write empties it (6.4 step 5a)

CREATE TABLE accepted_invite_token (     -- a room's accepted third-party invitation tokens (9.9, CR-W6-20; sync v5)
  room_nid   INTEGER NOT NULL,
  token      TEXT    NOT NULL,            -- third_party_invite.signed.token of a member event or its prev_content
  PRIMARY KEY (room_nid, token)
) STRICT, WITHOUT ROWID;  -- never deleted while the room is kept; the forgotten room's deletion drops its rows (16)

CREATE TABLE access_arrival (           -- agent access's arrival journal (AA 8.2, CR-W12-53 (1), CR-W12-93; sync v8)
  seq           INTEGER PRIMARY KEY,      -- one sequence for every source, monotonic within an epoch
  source        INTEGER NOT NULL,         -- ArrivalSource: room_event, own_membership, settle, gap, to_device, account_data
  type          TEXT    NOT NULL,         -- the event, account-data or to-device type ('' for a gap)
  room_nid      INTEGER,                  -- absent for to-device and global account data
  event_nid     INTEGER,                  -- absent for an invitation from stripped state, a gap, to-device, account data
  sender_nid    INTEGER,
  state_key     TEXT,
  ref_nid       INTEGER,                  -- to-device: the record its content went to (written by the kind that adds it)
  settles_seq   INTEGER,                  -- present iff source = settle
  flags         INTEGER NOT NULL,         -- ArrivalFlag bits: mentions_me, from_me, direct, first_contact, decryption_pending, highlight_pending, encrypted
  arrived_ms    INTEGER NOT NULL,         -- the homeserver's time as known (the 14-day bound)
  commit_seq    INTEGER NOT NULL,
  CHECK ((source = 3) = (settles_seq IS NOT NULL))
) STRICT;  -- written only while the account has a grant; at most 20,000 rows or 14 days, pruned at every 512th sequence;
           -- an evicted event's rows go in compaction's chunk (16)
CREATE INDEX access_arrival_event ON access_arrival (event_nid) WHERE event_nid IS NOT NULL;
CREATE INDEX access_arrival_pending ON access_arrival (seq) WHERE (flags & 32) != 0;  -- the settled watermark
CREATE TABLE access_arrival_epoch (     -- one row while the journal is written: 16 random bytes and the oldest sequence kept
  id INTEGER PRIMARY KEY CHECK (id = 1), epoch BLOB NOT NULL, oldest_seq INTEGER NOT NULL
) STRICT;

CREATE TABLE room_state (
  room_nid        INTEGER NOT NULL,
  type            TEXT    NOT NULL,
  state_key       TEXT    NOT NULL,
  event_nid       INTEGER NOT NULL,       -- the event in effect
  validity        INTEGER NOT NULL,       -- StateContentValidity: 1 valid, 2 invalidTreatedAbsent (backbone 8.2)
  source          INTEGER NOT NULL,       -- StateSource: 1 streamDelta, 2 snapshot, 3 legacyReplay
  written_commit  INTEGER NOT NULL,
  PRIMARY KEY (room_nid, type, state_key)
) STRICT, WITHOUT ROWID;
CREATE INDEX room_state_by_commit ON room_state (room_nid, written_commit, type);  -- the keys one commit wrote (10.1)

CREATE TABLE room_member (               -- decoded index of m.room.member rows of room_state (written with them)
  room_nid        INTEGER NOT NULL,
  user_nid        INTEGER NOT NULL,
  user_id         TEXT    NOT NULL,       -- user_ref.user_id of user_nid: the hero order of 10.2, read without a join
  membership      INTEGER NOT NULL,       -- Membership: 1 join, 2 invite, 3 knock, 4 leave, 5 ban, 6 unknown(raw kept in event)
  display_name    TEXT,                   -- present iff the content has a string displayname
  avatar_mxc      TEXT,                   -- present iff the content has a valid mxc avatar_url
  name_fold       TEXT,                   -- DisplayNames.key of display_name (look-alike key, 10.1); present iff it has something visible
  PRIMARY KEY (room_nid, user_nid)
) STRICT, WITHOUT ROWID;
CREATE INDEX room_member_by_user ON room_member (user_nid, membership);
CREATE INDEX room_member_by_membership ON room_member (room_nid, membership, user_id);  -- heroes in user-ID order (10.2)
CREATE INDEX room_member_by_name ON room_member (room_nid, display_name, membership);
CREATE INDEX room_member_by_fold ON room_member (room_nid, name_fold, membership, display_name);  -- members whose names look alike (10.1)

CREATE TABLE room_member_count (         -- maintained by the state writer with every room_member row (10.2)
  room_nid  INTEGER PRIMARY KEY,
  present   INTEGER NOT NULL,             -- rows of room_member that are join or invite, the user's included
  CHECK (present >= 0)
) STRICT;

CREATE TABLE member_profile_seen (       -- member content seen outside current state: display only (D7, 9.3)
  room_nid    INTEGER NOT NULL,
  user_nid    INTEGER NOT NULL,
  content     BLOB    NOT NULL,           -- exact JSON bytes of the member event's content (names render from it)
  event_nid   INTEGER,                    -- present iff the server returned the event envelope (pagination, /context,
                                          --   `format=event` lookups), or the search result a `profile_info` was given with;
                                          --   absent for a content-only answer (a lookup, a search's sender, 9.3)
  seen_commit INTEGER NOT NULL,
  PRIMARY KEY (room_nid, user_nid)
) STRICT, WITHOUT ROWID;

CREATE TABLE room_encryption (           -- absent row = unknown; never leaves state 2 (9.4)
  room_nid           INTEGER PRIMARY KEY,
  state              INTEGER NOT NULL,    -- RoomEncryptionState: 1 unencrypted, 2 encrypted
  confirmed_by       INTEGER NOT NULL,    -- EncryptionEvidence: 1 initialSyncSnapshot, 2 fullStateSnapshot, 3 stateEndpoint404,
                                          --   4 stateEndpointEvent, 5 streamStateEvent, 6 createdWithInitialState
  confirmed_commit   INTEGER NOT NULL,
  algorithm          TEXT,                -- present iff encrypted
  settings_event_nid INTEGER,             -- the first m.room.encryption seen; present iff encrypted
  downgrade          INTEGER NOT NULL,    -- DowngradeObservation: 1 none, 2 encryptionStateMissingOrInvalid
  rotation_period_ms   INTEGER,           -- the settings event's rotation_period_ms; present iff encrypted and stated
  rotation_period_msgs INTEGER,           -- the settings event's rotation_period_msgs; present iff encrypted and stated
                                          --   (both captured when the room becomes encrypted, so a redaction of the
                                          --   settings event cannot lower rotation to the spec defaults, 9.4)
  CHECK ((state = 2) = (algorithm IS NOT NULL)),
  CHECK ((state = 2) = (settings_event_nid IS NOT NULL)),
  CHECK (state = 2 OR downgrade = 1),
  CHECK (state = 2 OR (rotation_period_ms IS NULL AND rotation_period_msgs IS NULL))
) STRICT;

CREATE TABLE room_invite (               -- stripped state of an invite or knock (9.2)
  room_nid         INTEGER PRIMARY KEY,
  kind             INTEGER NOT NULL,      -- StrippedKind: 1 invite, 2 knock
  stripped         BLOB    NOT NULL,      -- exact JSON array of stripped events
  inviter_nid      INTEGER,               -- present iff the stripped state names the inviter
  digest           BLOB    NOT NULL,      -- SHA-256 of the own membership stripped event, identifies this invite
  received_commit  INTEGER NOT NULL
) STRICT;

CREATE TABLE invite_dismissal (          -- local dismissal survives restarts until a different invite arrives
  room_nid INTEGER PRIMARY KEY,
  digest   BLOB    NOT NULL,
  reason   INTEGER NOT NULL               -- DismissReason: 1 user, 2 serverForgotRoom, 3 inviterUnreachable, 4 ignoredInviter
) STRICT;

CREATE TABLE server_hint (               -- server-computed values kept as hints only (Law 17)
  room_nid             INTEGER PRIMARY KEY,
  heroes               BLOB,              -- JSON array; present iff the server sent m.heroes
  joined_count         INTEGER,           -- present iff sent
  invited_count        INTEGER,           -- present iff sent
  notification_count   INTEGER,           -- present iff sent
  highlight_count      INTEGER,           -- present iff sent
  updated_commit       INTEGER NOT NULL
) STRICT;
```

### 3.3 Module `sync`: events, timeline, gaps

```sql
CREATE TABLE event (
  event_nid      INTEGER PRIMARY KEY,     -- event_ref.event_nid
  room_nid       INTEGER NOT NULL,
  sender_nid     INTEGER NOT NULL,
  type           TEXT    NOT NULL,        -- outer type (m.room.encrypted until EI decrypts)
  state_key      TEXT,                    -- present iff the envelope has state_key
  origin_ts      INTEGER NOT NULL,        -- display only (clamped when shown)
  decode         INTEGER NOT NULL,        -- DecodeOutcome: 1 valid, 2 unrecognized, 3 malformed
  redaction      INTEGER NOT NULL,        -- RedactionState: 1 none, 2 redacted
  redacted_by    INTEGER,                 -- event_nid of the redaction; present iff redacted
  raw            BLOB    NOT NULL,        -- exact received bytes; replaced by the redacted form when redacted
  raw_size       INTEGER NOT NULL,
  first_arrival  INTEGER NOT NULL,        -- Arrival (7.6): diagnostic and call-history input only; never notification eligibility
  first_commit   INTEGER NOT NULL,
  timeline_entry INTEGER NOT NULL,        -- TimelineEntry: 1 stateOnly (only a state block carried it), 2 entered (a
                                          --   timeline writer stored it, also after a state block); the inputs of 8.1
  CHECK ((redaction = 2) = (redacted_by IS NOT NULL)),
  CHECK (raw_size <= 1048576)
) STRICT;
CREATE INDEX event_room_type ON event (room_nid, type);
CREATE INDEX event_member_key ON event (room_nid, state_key) WHERE type = 'm.room.member';
                                          -- the user's own member events (11.4, sync v7)

CREATE TABLE event_txn (                 -- own events: transaction ID <-> event, from /send responses and unsigned.transaction_id
  txn_id     TEXT    PRIMARY KEY,         -- TransactionId
  event_nid  INTEGER NOT NULL UNIQUE,
  intent_id  BLOB                         -- present iff the intent still exists
) STRICT, WITHOUT ROWID;

CREATE TABLE timeline_sequence (
  sequence_id       INTEGER PRIMARY KEY,
  room_nid          INTEGER NOT NULL,
  role              INTEGER NOT NULL,     -- SequenceRole: 1 main, 2 island
  membership_epoch  INTEGER NOT NULL,
  created_commit    INTEGER NOT NULL
) STRICT;
CREATE UNIQUE INDEX timeline_sequence_main ON timeline_sequence (room_nid) WHERE role = 1;

CREATE TABLE timeline_item (
  sequence_id     INTEGER NOT NULL,
  order_key       BLOB    NOT NULL,       -- OrderKey (7.1)
  kind            INTEGER NOT NULL,       -- ItemKind: 1 event, 2 gap, 3 boundary
  event_nid       INTEGER,                -- present iff kind = 1
  gap_id          INTEGER,                -- present iff kind = 2
  boundary        INTEGER,                -- Boundary: 1 roomStart, 2 visibilityLimit; present iff kind = 3
  inserted_commit INTEGER NOT NULL,
  PRIMARY KEY (sequence_id, order_key),
  CHECK ((kind = 1) = (event_nid IS NOT NULL)),
  CHECK ((kind = 2) = (gap_id IS NOT NULL)),
  CHECK ((kind = 3) = (boundary IS NOT NULL))
) STRICT, WITHOUT ROWID;
CREATE UNIQUE INDEX timeline_item_event ON timeline_item (event_nid) WHERE event_nid IS NOT NULL;   -- C45: one slot per event
CREATE UNIQUE INDEX timeline_item_gap ON timeline_item (gap_id) WHERE gap_id IS NOT NULL;

CREATE TABLE timeline_gap (
  gap_id          INTEGER PRIMARY KEY,
  sequence_id     INTEGER NOT NULL,
  backward_token  TEXT,                   -- PaginationToken for dir=b from the newer side; present iff known
  forward_token   TEXT,                   -- token for dir=f from the older side (a since/next_batch or end); present iff known
  cause           INTEGER NOT NULL,       -- GapCause: 1 limitedSync, 2 continuityLoss, 3 membershipEpoch, 4 bootstrap,
                                          --   5 islandEdge, 6 eviction, 7 roomTop, 8 suspectedSkip, 9 quarantined
  fill            INTEGER NOT NULL,       -- GapFill: 1 idle, 2 retrying, 3 unavailable
  attempts        INTEGER NOT NULL,
  last_failure    TEXT,                   -- FailureClass case name; present iff a fill failed
  created_commit  INTEGER NOT NULL,
  CHECK (backward_token IS NOT NULL OR forward_token IS NOT NULL),
  CHECK ((fill = 2) = (last_failure IS NOT NULL))
) STRICT;
CREATE INDEX timeline_gap_sequence ON timeline_gap (sequence_id);   -- a sequence's gaps (11.4, sync v6)
```

```sql
CREATE TABLE timeline_page_boundary (    -- `end` token recorded on the oldest item of each back-pagination page (16)
  sequence_id  INTEGER NOT NULL,
  order_key    BLOB    NOT NULL,
  token        TEXT    NOT NULL,
  PRIMARY KEY (sequence_id, order_key)
) STRICT, WITHOUT ROWID;

CREATE TABLE thread_item (               -- per-thread persisted order (8.5)
  root_nid        INTEGER NOT NULL,
  order_key       BLOB    NOT NULL,
  kind            INTEGER NOT NULL,       -- ItemKind: 1 event, 2 gap
  event_nid       INTEGER,                -- present iff kind = 1
  gap_id          INTEGER,                -- present iff kind = 2
  PRIMARY KEY (root_nid, order_key),
  CHECK ((kind = 1) = (event_nid IS NOT NULL)),
  CHECK ((kind = 2) = (gap_id IS NOT NULL))
) STRICT, WITHOUT ROWID;
CREATE UNIQUE INDEX thread_item_event ON thread_item (event_nid) WHERE event_nid IS NOT NULL;

CREATE TABLE thread_gap (
  gap_id      INTEGER PRIMARY KEY,
  root_nid    INTEGER NOT NULL,
  from_token  TEXT    NOT NULL,           -- `from` for /relations dir=b (a sync next_batch or relations next_batch)
  to_token    TEXT,                       -- `to`; present iff the older side is bounded by a known position
  fill        INTEGER NOT NULL,           -- GapFill
  attempts    INTEGER NOT NULL
) STRICT;

CREATE TABLE thread_state (
  root_nid            INTEGER PRIMARY KEY,
  room_nid            INTEGER NOT NULL,
  continuous_through  TEXT    NOT NULL,   -- next_batch of the last batch that appended a reply contiguously
  room_gap_seq        INTEGER NOT NULL    -- room_meta.live_gap_seq at that append
) STRICT;
```

`event` holds every event Fabric knows (timeline, state, fetched by ID,
relation sources); `timeline_item` holds only events placed in a room order.
An event in `event` with no `timeline_item` row is "known but unplaced" (for
example a reply target fetched by ID); it never renders inside a timeline.

### 3.4 Module `sync`: receipts, account data, outgoing, caches

```sql
CREATE TABLE receipt (
  room_nid        INTEGER NOT NULL,
  user_nid        INTEGER NOT NULL,
  receipt_type    INTEGER NOT NULL,       -- ReceiptType: 1 read, 2 readPrivate, 3 unknown (raw type kept in raw_type)
  raw_type        TEXT    NOT NULL,
  thread          INTEGER NOT NULL,       -- ReceiptThread: 1 unthreaded, 2 main, 3 thread
  thread_root_nid INTEGER NOT NULL,       -- thread root for thread = 3; -1 otherwise (primary-key placeholder, 3.5)
  event_nid       INTEGER NOT NULL,       -- the event the server's latest receipt for this key names (placed or not)
  receipt_ts      INTEGER,                -- present iff the receipt carried ts
  resolved_key    BLOB,                   -- the greatest main-sequence OrderKey of any event this key's receipts have
                                          --   named; present iff one of them is placed in main; never decreases (11.1)
  updated_commit  INTEGER NOT NULL,
  PRIMARY KEY (room_nid, user_nid, raw_type, thread, thread_root_nid),
  CHECK ((thread = 3) = (thread_root_nid <> -1))
) STRICT;
CREATE INDEX receipt_event ON receipt (event_nid);  -- whether a receipt names an event (16, CR-W12-24)
CREATE INDEX receipt_thread_root ON receipt (thread_root_nid) WHERE thread = 3;  -- whether a receipt's thread is rooted at it

CREATE TABLE fully_read (                -- own m.fully_read marker per room
  room_nid     INTEGER PRIMARY KEY,
  event_nid    INTEGER NOT NULL,          -- the event the latest marker names (placed or not)
  resolved_key BLOB                       -- greatest main-sequence key the marker has named; present iff one is placed (11.1)
) STRICT;

CREATE TABLE account_data (
  scope       INTEGER NOT NULL,           -- AccountDataScope: 1 global, 2 room
  room_nid    INTEGER NOT NULL,           -- the room for scope 2; -1 for scope 1 (see note below)
  type        TEXT    NOT NULL,
  content     BLOB    NOT NULL,           -- exact JSON bytes
  decode      INTEGER NOT NULL,           -- DecodeOutcome for Fabric-modelled types
  updated_commit INTEGER NOT NULL,
  PRIMARY KEY (scope, room_nid, type),
  CHECK ((scope = 1) = (room_nid = -1))
) STRICT, WITHOUT ROWID;

CREATE TABLE marked_unread_clear (       -- rooms whose m.marked_unread reads false only because an own receipt cleared it locally (11.3, 11.5)
  room_nid    INTEGER PRIMARY KEY
) STRICT;
```

The `room_nid = -1` for global rows is a primary-key placeholder: SQLite
treats `NULL`s in a key as distinct, so a nullable key column would allow
duplicate rows. It is pinned by `CHECK` to `scope = 1` and no Swift API exposes
it (the repository takes `AccountDataScope.global` or `.room(RoomId)`).

```sql
CREATE TABLE ignored_user (user_nid INTEGER PRIMARY KEY, since_commit INTEGER NOT NULL) STRICT;

CREATE TABLE direct_entry (              -- decoded m.direct, one row per (user, room) entry; malformed entries kept (13.3)
  user_key   TEXT    NOT NULL,            -- the key exactly as in the document (may not be a valid user ID)
  room_key   TEXT    NOT NULL,            -- the array element exactly as in the document
  validity   INTEGER NOT NULL,            -- DirectEntryValidity: 1 valid, 2 invalidUserKey, 3 invalidRoomValue
  PRIMARY KEY (user_key, room_key)
) STRICT, WITHOUT ROWID;

CREATE TABLE direct_held (               -- a guest's accepted direct invites, kept until the upgrade writes them to m.direct (9.5, 9.10)
  room_nid      INTEGER PRIMARY KEY,
  inviter_nid   INTEGER NOT NULL,
  held_commit   INTEGER NOT NULL
) STRICT;

CREATE TABLE carried_from (              -- retired guest stores whose held state sync.carryHeld applied (9.10)
  account_key   TEXT    PRIMARY KEY,     -- AccountKey of a retired store of the user whose registry access is guest
  carried_commit INTEGER NOT NULL
) STRICT;

CREATE TABLE outgoing (                  -- local echo and send state of room-scoped intents (12)
  txn_id          TEXT    PRIMARY KEY,    -- TransactionId: identity for life
  intent_id       BLOB    NOT NULL,
  room_nid        INTEGER NOT NULL,
  lane_seq        INTEGER NOT NULL,       -- display order equals queue order
  kind            INTEGER NOT NULL,       -- OutgoingKind: 1 message, 2 media, 3 reaction, 4 edit, 5 redaction, 6 sticker,
                                          --   7 poll, 8 stateChange, 9 callSignal, 10 location, 11 verification
                                          --   (an in-room verification event, never an echo row or a preview, 12.1),
                                          --   12 pollResponse, 13 pollEnd (sync 13: a vote and a poll's end, never
                                          --   an echo row or a preview; a queued vote is the poll's own vote, 8.10)
  target_kind     INTEGER NOT NULL,       -- RelationTarget: 1 none, 2 event, 3 pendingTxn
  target_event_nid INTEGER,               -- present iff target_kind = 2
  target_txn      TEXT,                   -- present iff target_kind = 3
  thread_root_nid INTEGER,                -- present iff sent into a thread
  content         BLOB    NOT NULL,       -- sealed plaintext content used for the echo and for encryption at transmit
  phase           INTEGER NOT NULL,       -- OutgoingPhase (12.3)
  progress        INTEGER,                -- bytes uploaded; present iff phase = uploading; coarse: written when each file starts and ends (live progress is on the transfer board; CR-W7-7)
  failure         TEXT,                   -- phase detail as compact JSON: the prerequisite (waiting), the total (uploading), the block or failure (blocked, failed); CR-W7-7
  event_nid       INTEGER,                -- present iff phase = sent
  created_commit  INTEGER NOT NULL,
  CHECK ((target_kind = 2) = (target_event_nid IS NOT NULL)),
  CHECK ((target_kind = 3) = (target_txn IS NOT NULL))
) STRICT, WITHOUT ROWID;
CREATE INDEX outgoing_room ON outgoing (room_nid, lane_seq);

CREATE TABLE receipt_outbox (            -- desired own receipts and markers; one row per key (11.5)
  room_nid        INTEGER NOT NULL,
  kind            INTEGER NOT NULL,       -- OwnMarkerKind: 1 read, 2 readPrivate, 3 fullyRead
  thread          INTEGER NOT NULL,       -- ReceiptThread
  thread_root_nid INTEGER NOT NULL,       -- thread root for thread = 3; -1 otherwise (primary-key placeholder, 3.5)
  event_nid       INTEGER NOT NULL,
  desired_key     BLOB    NOT NULL,       -- OrderKey; the outbox never moves backwards
  sent_key        BLOB,                   -- present iff a request for some position was acknowledged
  PRIMARY KEY (room_nid, kind, thread, thread_root_nid),
  CHECK ((thread = 3) = (thread_root_nid <> -1))
) STRICT;
CREATE INDEX receipt_outbox_event ON receipt_outbox (event_nid);  -- whether an own marker names an event (16, CR-W12-24)
CREATE INDEX receipt_outbox_thread_root ON receipt_outbox (thread_root_nid) WHERE thread = 3;

CREATE TABLE typing_outbox (             -- the typing state to announce per room; coalesces sync.typing (12.1, CR-W6-10)
  room_nid        INTEGER PRIMARY KEY,
  desired         INTEGER NOT NULL,       -- OwnTyping: 1 typing, 2 stopped
  revision        INTEGER NOT NULL,       -- grows by one with every typing command of the room
  sent_revision   INTEGER,                -- present iff a request for some revision was acknowledged
  CHECK (revision > 0)
) STRICT;

CREATE TABLE presence_outbox (           -- the presence the user chose; coalesces sync.presence, read by 6.3 step 2 (12.1, CR-W6-10)
  id              INTEGER PRIMARY KEY CHECK (id = 1),
  desired         INTEGER NOT NULL,       -- OwnPresence: 1 online, 2 unavailable, 3 offline
  revision        INTEGER NOT NULL,       -- grows by one with every presence command
  sent_revision   INTEGER,                -- present iff a request for some revision was acknowledged
  status          TEXT,                   -- the status_msg every publish sends ('' clears); absent until a choice sets or clears it (sync v4, CR-W6-17)
  CHECK (revision > 0)
) STRICT;

CREATE TABLE shared_document_pending (    -- local echo of an in-flight shared-document patch (13.2)
  intent_id   BLOB    PRIMARY KEY,
  doc_key     TEXT    NOT NULL,           -- SharedDocumentKey encoding
  patch       BLOB    NOT NULL            -- sealed typed patch
) STRICT, WITHOUT ROWID;
CREATE INDEX shared_document_pending_key ON shared_document_pending (doc_key);

CREATE TABLE bulk_operation (            -- groups the intents of one bulk membership action (9.9)
  op_id       BLOB    NOT NULL,
  intent_id   BLOB    NOT NULL,
  room_nid    INTEGER NOT NULL,
  PRIMARY KEY (op_id, intent_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE event_fetch (               -- by-ID loader cache, including negative results (8.8)
  room_nid    INTEGER NOT NULL,
  event_id    TEXT    NOT NULL,
  outcome     INTEGER NOT NULL,           -- FetchOutcome: 1 stored, 2 notFound, 3 forbidden, 4 failing
  attempts    INTEGER NOT NULL,
  recorded_commit INTEGER NOT NULL,       -- commit of the last outcome write; negative rows pruned after 100,000 (16)
  PRIMARY KEY (room_nid, event_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE sender_lookup (             -- senders of placed events whose member event the store lacks (9.3)
  room_nid    INTEGER NOT NULL,
  user_nid    INTEGER NOT NULL,
  outcome     INTEGER NOT NULL,           -- SenderLookupOutcome: 1 pending, 2 resolved, 3 notMember, 4 failing
  attempts    INTEGER NOT NULL,
  queued_commit INTEGER NOT NULL,
  PRIMARY KEY (room_nid, user_nid)
) STRICT, WITHOUT ROWID;

CREATE TABLE space_hierarchy_cache (     -- /hierarchy pages for unjoined intermediate spaces (9.6)
  space_room_id   TEXT    NOT NULL,
  page            INTEGER NOT NULL,
  body            BLOB    NOT NULL,       -- exact response bytes
  fetched_commit  INTEGER NOT NULL,
  PRIMARY KEY (space_room_id, page)
) STRICT, WITHOUT ROWID;

CREATE TABLE bootstrap_plan (
  room_nid   INTEGER PRIMARY KEY,
  priority   INTEGER NOT NULL,            -- lower first: rank in the skeleton's activity order
  state      INTEGER NOT NULL,            -- BootstrapChunkState: 1 pending, 2 inFlight, 3 done
  attempts   INTEGER NOT NULL
) STRICT;

CREATE TABLE room_health (
  room_nid        INTEGER PRIMARY KEY,
  state           INTEGER NOT NULL,       -- RoomHealthState: 2 degraded, 3 repairing (healthy rooms have no row)
  reason          INTEGER NOT NULL,       -- RoomAnomaly code (6.9)
  detected_commit INTEGER NOT NULL,
  repairs         INTEGER NOT NULL
) STRICT;

CREATE TABLE compaction_state (          -- the compaction job's record and the user's storage settings (16); absent: defaults
  id                 INTEGER PRIMARY KEY CHECK (id = 1),
  last_run_commit    INTEGER NOT NULL,    -- commit at which the last run finished
  over_budget_bytes  INTEGER,             -- present iff that run ended over budget: BudgetStanding.overBudget(reached:commit:)
  over_budget_commit INTEGER,             -- present iff over_budget_bytes
  checkpoint         INTEGER NOT NULL,    -- CheckpointStanding: 1 current, 2 deferred (checkpointDeferred)
  budget_bytes       INTEGER NOT NULL,    -- default 4 GB
  encrypted_history  INTEGER NOT NULL,    -- EncryptedHistoryRetention: 1 evictable, 2 keptAll ("Keep all encrypted history")
  CHECK ((over_budget_bytes IS NULL) = (over_budget_commit IS NULL)),
  CHECK (budget_bytes > 0)
) STRICT;

CREATE TABLE room_opened (               -- the newest opening of a room for display (16 "rooms not opened for 30 days")
  room_nid   INTEGER PRIMARY KEY,
  opened_ms  INTEGER NOT NULL             -- homeserver time of the opening; moves forward only
) STRICT;
```

### 3.5 Module `sync`: projection outputs

Projection tables are written only by their projection (backbone 2.3).

```sql
-- RelationsIndex (8)
CREATE TABLE event_relation (
  relating_nid   INTEGER PRIMARY KEY,     -- the event carrying m.relates_to (or the provisional outgoing row, see source)
  room_nid       INTEGER NOT NULL,
  target_nid     INTEGER NOT NULL,        -- interned even when the target is unknown
  rel_type       INTEGER NOT NULL,        -- RelationType: 1 replace, 2 annotation, 3 thread, 4 reference, 5 unknown
  raw_rel_type   TEXT    NOT NULL,
  sender_nid     INTEGER NOT NULL,
  key            TEXT,                    -- annotation key as sent; present iff annotation
  key_norm       TEXT,                    -- grouping key (variation selectors removed, NFC); present iff annotation
  validity       INTEGER NOT NULL,        -- RelationValidity: 1 valid, 2 invalid(reason in validity_reason), 3 redacted,
                                          --   4 pendingDecryption (an m.replace whose new content is not decrypted yet)
  validity_reason INTEGER,                -- present iff validity = 2
  order_ts       INTEGER NOT NULL,        -- origin_server_ts, used only for edit selection (D20)
  CHECK ((rel_type = 2) = (key IS NOT NULL)),
  CHECK ((validity = 2) = (validity_reason IS NOT NULL))
) STRICT;
CREATE INDEX event_relation_target ON event_relation (target_nid, rel_type, validity);
CREATE INDEX event_relation_room ON event_relation (room_nid, rel_type, validity, target_nid);  -- a room's rows (6.9)

CREATE TABLE event_thread (               -- one thread assignment per stored event (8.5)
  event_nid  INTEGER PRIMARY KEY,
  thread     INTEGER NOT NULL,            -- ThreadAssignment: 1 main, 2 thread, 3 unresolved
  root_nid   INTEGER,                     -- present iff thread = 2
  waits_on   INTEGER,                     -- target event_nid; present iff thread = 3
  CHECK ((thread = 2) = (root_nid IS NOT NULL)),
  CHECK ((thread = 3) = (waits_on IS NOT NULL))
) STRICT;
CREATE INDEX event_thread_root ON event_thread (root_nid) WHERE root_nid IS NOT NULL;
CREATE INDEX event_thread_waits ON event_thread (waits_on) WHERE waits_on IS NOT NULL;

CREATE TABLE event_effective (            -- effective content pointer (8.3)
  event_nid       INTEGER PRIMARY KEY,
  edit_nid        INTEGER,                -- winning valid replacement; present iff edited
  pending_edit_txn TEXT,                  -- queued own edit (outgoing.txn_id); present iff one exists
  edit_count      INTEGER NOT NULL,
  content_version BLOB    NOT NULL        -- SHA-256 over (event raw or redacted form, edit raw, decryption versions)
) STRICT;

CREATE TABLE reaction_aggregate (
  target_nid  INTEGER NOT NULL,
  key_norm    TEXT    NOT NULL,
  room_nid    INTEGER NOT NULL,           -- the target's home when written: the room it is stored in, else the room it
                                          --   was first named from (rewritten when the home changes)
  count       INTEGER NOT NULL,           -- distinct senders over valid rows
  own_relating_nid INTEGER,               -- present iff the user's confirmed reaction with this key exists
  own_txn     TEXT,                       -- present iff the user's reaction with this key is still outgoing
  first_order INTEGER NOT NULL,           -- smallest relating_nid, stable display order of keys
  PRIMARY KEY (target_nid, key_norm)
) STRICT, WITHOUT ROWID;
CREATE INDEX reaction_aggregate_room ON reaction_aggregate (room_nid, target_nid);  -- a room's aggregates (6.9)

CREATE TABLE thread_summary (
  root_nid          INTEGER PRIMARY KEY,
  room_nid          INTEGER NOT NULL,
  reply_count       INTEGER NOT NULL,     -- known replies, placed or not
  server_count      INTEGER,              -- present iff a bundle reported m.thread.count (8.9)
  latest_nid        INTEGER NOT NULL,     -- latest reply by main-sequence order, else by first_commit
  participated      INTEGER NOT NULL,     -- Participation: 1 no, 2 yes
  activity_commit   INTEGER NOT NULL
) STRICT;
CREATE INDEX thread_summary_room ON thread_summary (room_nid, activity_commit);
CREATE INDEX thread_summary_latest ON thread_summary (latest_nid);  -- whether a thread's latest reply is an event (16, CR-W12-24)

-- RoomSummary (10)
CREATE TABLE room_summary (
  room_nid          INTEGER PRIMARY KEY,
  display_name      BLOB    NOT NULL,     -- encoded RoomDisplayName (10.2); never empty, formatted by presentation
  name_source       INTEGER NOT NULL,     -- NameSource: 1 name, 2 canonicalAlias, 3 heroes, 4 emptyWas, 5 inviter, 6 roomId
  avatar_mxc        TEXT,                 -- present iff a valid avatar is derivable
  kind              INTEGER NOT NULL,     -- RoomKind: 1 room, 2 space, 3 unknown(type in raw state)
  directness        INTEGER NOT NULL,     -- Directness: 1 notDirect, 2 direct
  encryption        INTEGER NOT NULL,     -- EncryptionDisplay: 1 unknown, 2 unencrypted, 3 encrypted, 4 encryptedDowngradeWarning
  latest_kind       INTEGER NOT NULL,     -- LatestKind: 1 none, 2 event, 3 outgoing
  latest_event_nid  INTEGER,              -- present iff latest_kind = 2
  latest_txn        TEXT,                 -- present iff latest_kind = 3
  preview_text      BLOB,                 -- sealed for encrypted rooms; present iff a preview exists
  preview_state     INTEGER NOT NULL,     -- PreviewState: 1 text, 2 undecryptable, 3 redacted, 4 media, 5 none
  bump_commit       INTEGER NOT NULL,     -- activity key part 1 (10.4)
  bump_ts           INTEGER NOT NULL,     -- activity key part 2, clamped origin_server_ts
  send_queue        INTEGER NOT NULL,     -- SendQueueState: 1 empty, 2 pending, 3 failed
  tags              BLOB    NOT NULL,     -- JSON of tag names with order, from m.tag
  predecessor_nid   INTEGER,              -- present iff m.room.create names a predecessor
  successor_nid     INTEGER,              -- present iff a valid m.room.tombstone exists
  health            INTEGER NOT NULL,     -- SummaryHealth: 1 healthy, 2 degraded
  CHECK ((latest_kind = 2) = (latest_event_nid IS NOT NULL)),
  CHECK ((latest_kind = 3) = (latest_txn IS NOT NULL))
) STRICT;
CREATE INDEX room_summary_successor ON room_summary (successor_nid) WHERE successor_nid IS NOT NULL;
                                          -- the predecessors of one room (10.5, 9.8; sync v6)

CREATE TABLE member_display (             -- disambiguated names, recomputed for colliding names only
  room_nid  INTEGER NOT NULL,
  user_nid  INTEGER NOT NULL,
  name      TEXT    NOT NULL,             -- display name, or "name (user id)" when ambiguous
  PRIMARY KEY (room_nid, user_nid)
) STRICT, WITHOUT ROWID;

-- UnreadCounts (11)
CREATE TABLE room_unread (
  room_nid        INTEGER NOT NULL,
  thread          INTEGER NOT NULL,       -- UnreadScope: 1 room total, 2 main, 3 thread
  root_nid        INTEGER NOT NULL,       -- thread root; -1 for scopes 1 and 2 (CHECK below, never exposed)
  unread          INTEGER NOT NULL,
  notify          INTEGER NOT NULL,
  highlight       INTEGER NOT NULL,
  certainty       INTEGER NOT NULL,       -- bitset of UnreadUncertaintyCause (section 22, row 22.1) in bits 0-7; 0 = exact;
                                          --   bits 8-31 the undecryptable count; bits 32-62 a timeline row's oldest
                                          --   gap after its read position when it has the gap flag (11.4), else 0
  marked_unread   INTEGER NOT NULL,       -- MarkedUnread: 1 no, 2 yes (m.marked_unread)
  PRIMARY KEY (room_nid, thread, root_nid),
  CHECK ((thread = 3) = (root_nid <> -1))
) STRICT, WITHOUT ROWID;

-- RoomListOrder (10.5)
CREATE TABLE room_list_entry (
  room_nid   INTEGER PRIMARY KEY,
  section    INTEGER NOT NULL,            -- ListSection: 1 invites, 2 favourites, 3 rooms, 4 lowPriority, 5 serverNotices
  sort_key   BLOB    NOT NULL             -- memcmp order: section, the choosing tag's order, inverted bump_commit, inverted bump_ts, room_nid
) STRICT;
CREATE UNIQUE INDEX room_list_order ON room_list_entry (sort_key);
CREATE TABLE room_user_tag (              -- one row per listed room and user tag (10.5, CR-W3-15)
  tag_name   TEXT    NOT NULL,            -- the tag's name in m.tag (u.work, work)
  room_nid   INTEGER NOT NULL,
  sort_key   BLOB    NOT NULL,            -- memcmp order under the tag: the tag's order, inverted bump_commit, inverted bump_ts, room_nid
  PRIMARY KEY (room_nid, tag_name)
) STRICT, WITHOUT ROWID;
CREATE UNIQUE INDEX room_user_tag_order ON room_user_tag (tag_name, sort_key);
CREATE TABLE room_list_rekey (room_nid INTEGER PRIMARY KEY) STRICT;  -- rooms whose entry a migration asked to write again (RoomListRekeyJob)

-- SpaceGraph (9.6)
CREATE TABLE space_edge (
  parent_nid  INTEGER NOT NULL,
  child_nid   INTEGER NOT NULL,
  origin      INTEGER NOT NULL,           -- EdgeOrigin: 1 child, 2 parentCanonical, 3 parentClaim, 4 both
  order_str   TEXT,                       -- validated `order`; present iff valid
  edge_ts     INTEGER NOT NULL,           -- origin_server_ts of the m.space.child event (spec ordering, 9.6)
  PRIMARY KEY (parent_nid, child_nid)
) STRICT, WITHOUT ROWID;
CREATE TABLE space_closure (              -- descendants of each joined space, cycle-safe
  space_nid  INTEGER NOT NULL,
  room_nid   INTEGER NOT NULL,
  depth      INTEGER NOT NULL,
  PRIMARY KEY (space_nid, room_nid)
) STRICT, WITHOUT ROWID;
```

The `-1` placeholders (`account_data.room_nid`, `receipt.thread_root_nid`,
`receipt_outbox.thread_root_nid`, `room_unread.root_nid`) are the only ones in
DC's schema; each exists because a nullable key column would admit duplicate
keys, each is pinned by `CHECK` to an enum column, and each is mapped to an
enum in the repository layer (section 22, row 22.10).

### 3.6 Module `search` (FabricSearch)

```sql
CREATE TABLE search_doc (
  doc_id          INTEGER PRIMARY KEY,    -- SearchDocKey (14.3): clamped origin_server_ts in ms << 16 | tie counter;
                                          --   message-time order, equal to search_fts.rowid
  event_nid       INTEGER NOT NULL UNIQUE,
  room_nid        INTEGER NOT NULL,
  content_version BLOB    NOT NULL,       -- event_effective.content_version indexed
  text            BLOB    NOT NULL,       -- sealed effective plain text (post-filter and snippets, 14.5)
  kind            INTEGER NOT NULL DEFAULT 1 -- SearchDocumentKind: message 1, serverNotice 2 (v2; 14.2, CR-W6-15)
) STRICT;
CREATE INDEX search_doc_room ON search_doc (room_nid, doc_id);

CREATE VIRTUAL TABLE search_fts USING fts5(
  tokens, content='', contentless_delete=1, detail=none, tokenize='ascii'
);                                        -- rowid = search_doc.doc_id; blind tokens including one room token (14.3)

CREATE TABLE search_pending (
  event_nid   INTEGER PRIMARY KEY,
  reason      INTEGER NOT NULL,           -- PendingReason: 1 overBudget, 2 awaitingPlaintext, 3 retry
  attempts    INTEGER NOT NULL
) STRICT;

CREATE TABLE search_coverage (
  room_nid           INTEGER PRIMARY KEY,
  indexed            INTEGER NOT NULL,
  pending            INTEGER NOT NULL,
  undecryptable      INTEGER NOT NULL,
  unindexable        INTEGER NOT NULL,    -- malformed or no text
  reaches_start      INTEGER NOT NULL,    -- HistoryReach: 1 gapsRemain, 2 reachesRoomStart, 3 reachesVisibilityLimit
  updated_commit     INTEGER NOT NULL
) STRICT;

CREATE VIRTUAL TABLE room_directory_tri  USING fts5(name, alias, topic, members, tokenize='trigram remove_diacritics 1');
CREATE VIRTUAL TABLE room_directory_word USING fts5(name, alias, topic, members,
  tokenize='unicode61 remove_diacritics 2', prefix='1 2');
CREATE VIRTUAL TABLE people_tri  USING fts5(display_name, user_id, tokenize='trigram remove_diacritics 1');
CREATE VIRTUAL TABLE people_word USING fts5(display_name, user_id,
  tokenize='unicode61 remove_diacritics 2', prefix='1 2');
```

Room and people tables hold names that are already plaintext in room state;
only message text goes through the blind index.

Version 3 (`search-store-v3`, search engine options 4.3) adds the account store's side of the search file, empty, in a
constant-time step; the blind tables above keep answering until the search file is built, and version 4 drops them:

```sql
CREATE TABLE search_outbox (              -- search-file changes this store committed that the search file's database
  seq             INTEGER PRIMARY KEY,    --   file is not known to hold; deleted only up to its checkpointedCommit, and
  change          INTEGER NOT NULL,       --   applied again at open (idempotent): a power cut is repaired from here,
  event_id        TEXT,                   --   never by a rebuild. SearchOutboxChange: 1 upsert, 2 removal, 3 removal of
  room_id         TEXT    NOT NULL,       --   a whole conversation (forgotten, or no longer readable); identifiers, not
  content_version BLOB    NOT NULL,       --   interned numbers, so a change resolves after eviction; event_id NULL
  written_commit  INTEGER NOT NULL,       --   exactly for 3; one row per event and per removed conversation
  CHECK ((change = 3) = (event_id IS NULL))
) STRICT;
CREATE UNIQUE INDEX search_outbox_event ON search_outbox (event_id) WHERE event_id IS NOT NULL;
CREATE UNIQUE INDEX search_outbox_room ON search_outbox (room_id) WHERE change = 3;
CREATE INDEX search_outbox_commit ON search_outbox (written_commit);
CREATE TABLE search_kept (                -- the store's word on a searchable message whose event row is gone
  event_key       BLOB    PRIMARY KEY,    -- first 16 bytes of SHA-256 of the event ID (SearchModule.keptKey)
  room_nid        INTEGER NOT NULL,
  content_version BLOB    NOT NULL,       -- the version search may show, first 16 bytes
  state           INTEGER NOT NULL        -- SearchKeptState: 1 current, 2 replaced
) STRICT, WITHOUT ROWID;
CREATE INDEX search_kept_room ON search_kept (room_nid);
CREATE TABLE search_state (               -- SearchStateKey -> value; a missing key takes its default:
  key   TEXT PRIMARY KEY,                 --   answering (SearchIndexGeneration, default blind), buildCursor;
  value ANY  NOT NULL                     --   the page key's generation (default 1) and salt (16 bytes, drawn for each
) STRICT, WITHOUT ROWID;                  --   file created), their pending and previous values (2.8.3, 2.8.9); and
                                          --   appliedCommit, the search file's last applied commit as this store saw
                                          --   it, compared at every open: a mismatch rebuilds the search file
```

The rule behind both (the lead's, 2026-11-17): an ordinary power cut is repaired from the outbox, never answered with a
rebuild. A rebuild reads the store, and for a message eviction removed the search record is the only copy of its text,
so a rebuild loses every evicted message's record. Hence the store raises its `appliedCommit` only up to the search
file's `checkpointedCommit` (the writer's `SearchFileStage`), so a power cut that takes the search file's last commits
never leaves the file behind the store's copy; the mismatch that rebuilds is only a file or page put back from an older
copy, or a store older than its search file. `SearchFilePowerLossTests` cuts the power at every durable instant of
messages stored, drained and checkpointed and finds, after every restart, no record missing and no rebuild.

**The store is the authority for every search result** (the lead's decision of 2026-11-17). A result never shows text the
store knows was deleted or replaced, nor a message the person may no longer read, also for a message evicted from the
store, when the writer missed an update, and when the search file is older than the store. The event row vouches for
a message the store holds; `search_kept` vouches for a searchable message whose event row is gone. Its rows:

| When | Who | What happens to the message's `search_kept` row | In which transaction |
|---|---|---|---|
| Eviction deletes a message (not state; `m.room.message`, `m.room.encrypted`, `m.sticker` or a poll start), not redacted, with an effective content version | the compaction job's eviction phase (`SearchEviction.eventsWillBeDeleted`, `SearchKeptTrigger`), from the event's own rows just before the chunk deletes them, never from the old index or the search file | inserted: key, conversation, the first 16 bytes of `event_effective.content_version`, `current`; where the old index holds the message with text this is exactly the row the old rule wrote, and it still holds once `search` 4 drops the old index | the chunk that deletes the event |
| A search file exists (`search_state.salt`) and may not hold a message's record yet: its move has not finished (`moved` differs from its salt), or an outbox row of the message is newer than the file's applied commit as the store saw it (`appliedCommit`, which the writer writes after each applied batch) | the eviction participant's `waitsInPlace` | none: the message stays in place with its page until the file holds it, while the store is within `CompactionPolicy.waitAllowancePercent` (25%) past its budget; so no message's text is lost to eviction in the move's window or between a change and the writer's applying it. Past the allowance (a move that stalls, a damaged file thrown away and moved again, a file that cannot be opened) eviction takes such messages anyway: the store never grows more than a quarter past its budget for a wait. Each such message gets a `notInFile` row (state 3) instead of a `current` one; the conversation's search coverage counts them (`SearchCoverage.unreachable`, `SearchKeptRows.unreachableCount`) and never claims completeness while any remain, and the eviction gap left in the timeline is where the history fetch asks the server for them again; a page that brings a message back stores it, the writer indexes it and its row goes | |
| History is stored as search records without its events (no path does this today; part D's history fetch places pages with their events) | the writer's batch path, once such a path exists | inserted per record, with the record's version, `current` | one store transaction per chunk holding its `search_kept` rows and its outbox rows (about 1,000 small inserts), committed before the search file's chunk, so a lost search commit is redone |
| A redaction of the message arrives | `RedactionCascade.apply`, target not stored | deleted (by event ID, through `keptKey`), whether or not sync marks `redactions` at the evicted event; the writer's removal by `event_id` in the outbox takes the record out of the search file | the transaction that records the redaction |
| The person forgets the conversation | the compaction job's forgotten-rooms phase (`EvictionParticipant.forgottenRoomRowsDeleted`) | every row of the conversation deleted (`search_kept_room`), at most a chunk's rows at a time; a forgotten room's own events write none | bounded chunks after the forget; its results are hidden from the forget on, by the reader's conversation check |
| An edit of the evicted original arrives | the relations index (`RelationsIncrementalRun`) | version set to the edit's (`SearchKeptRows.editVersion`), state `replaced` until the writer indexes the edit's text into the original's record under that version (the drain, from the edit's outbox row), then `current` (`SearchFileStage`, `SearchKeptRows.confirm`, once that row is durable in the search file) | the transaction that stores the edit; the confirmation in the first store transaction after the search file's checkpoint |
| The event is stored again (a back-fill brings it back) | the search projection, as it writes the event's new document | deleted: the event row vouches again | the transaction that stores the event |
| Sign-out | the store is deleted | gone with the store | |

The reader checks every hit before it is shown or returned to a program, in the page's read transaction (about 30 point
reads a page); `SearchVouch.check` is the message half of the check:

| The store holds | The hit is |
|---|---|
| the event row, not redacted, its effective version equal to the record's | shown |
| the event row, redacted or at another version | not shown; reported to the damage sink, the writer re-indexes or removes it |
| no event row; a `search_kept` row, `current`, version equal to the record's | shown |
| no event row; a `search_kept` row at another version or `replaced` | not shown; reported to the damage sink |
| the event row or the `search_kept` row in another conversation than the record's | not shown; reported to the damage sink |
| neither | not shown; reported to the damage sink, the writer removes the record |
| a hit whose key has no `search_record` | not shown; reported to the damage sink as `noRecord` (the reader's) |
| any of the above, in a conversation whose forget the compaction job is carrying out (its `job_mark`, `SearchVouch.conversationShown`) | not shown; once the job removes the mark the conversation's kept rows are gone, so its evicted hits fall under "neither" |
| any of the above, in a conversation the person left or was banned from | shown up to the leave, as its history is |
| any of the above, in a conversation the person is only invited to or has knocked on, or one the store has no membership for | not shown |

Size: about 45 bytes a row, about 45 MB per million messages whose events are gone; nothing for messages the store holds.
These rows are the one growth of the store that eviction does not take back (DC 16's daily growth test counts one per
evicted message): they go when the conversation is forgotten, or when the search file drops the record, which no
budget of the search file does yet.

Why not permanent outbox rows instead (decision 2b of 2026-11-17, on the writer's numbers): keeping a
versioned outbox row per message forever costs about 100 bytes a message, with the event and room IDs in clear, about
100 MB per million messages, for every message and not only evicted ones. It would buy no rebuild either: outbox rows
carry identifiers, not text. A rebuild of the search file reads the store's events. A record whose event is gone lives
only in the search file, so a lost search file loses it; the writer's rebuild then deletes the `search_kept` rows it
cannot match to a record (`SearchKeptReconciliation`: conversation by conversation through `search_kept_room`, a
bounded chunk of keys per store transaction, a row kept when the rebuilt file holds a record of its key; with a fresh
empty file every row goes).

Upgrading `search` from an older version, one step per transaction, the catalog's version written with each step (a
store stopped between steps resumes at the next one):

| From | Steps | What each does |
|---|---|---|
| 1 | 1 → 2, then 2 → 3, in the same upgrade | 1 → 2: `search_doc.kind` added, every document `message`, and `rebuild(messageIndex)` queued for `searchVerification`, which classifies every stored event again so server notices get their kind (listed as messages until it runs); 2 → 3 as below |
| 2 | 2 → 3 | `search_outbox` and its three indexes, `search_state`, `search_kept` and its room index, all empty (constant time); messages evicted before the upgrade never had a search record, so nothing is owed to them |
| 3 | none | |

The search file is not a step of the account store: when the account opens at `search` 3 and `search.sqlite` is
missing, the file layer creates it (`creationSettings`, then `creation`) and records `searchFile` 1. A test that fakes
an older store drops every table the older version never had (`SearchModule.versionThreeTables` below 3) before it
lowers the recorded version, or the next step runs into tables that already exist.

The search file, `search.sqlite` beside the store, sealed page by page (2.8) and attached to the store's connections
as `search`, has its own module `searchFile` (version 1, `SearchFileModule`): `search_record` (one row per indexed
message, kept when eviction deletes the event: text, conversation, sender, thread root, kinds, content version, the
analyser revision), `search_text` (FTS5 `detail=full`, `prefix='3'`, contentless with deletes, over the tokenizer
`fabric`, which puts a word's form, accented spelling and compound-part mark at the word's own position; column `t`
the text's tokens, `f` the field tokens for `in:`, `from:`, `has:`, `is:` and threads), `search_meta` (`formsBuild`,
`analyzer`, `appliedCommit`, `checkpointedCommit`, `built`, `sealedWrites`, `moveBatch`, `checkpointedMoveBatch`;
`value ANY`, the key names in FabricStore's `SearchMetaKey`; the background checkpointer records `checkpointedCommit`,
the `appliedCommit` read just before a pass that copied the whole log, the bound up to which the writer deletes outbox
rows, and beside it `checkpointedMoveBatch`, the `moveBatch` read just before that pass, the batch up to which the
store may mirror a conversation the move finished as moved), `use_conversation` and `use_person` (R7, R8, R12: last send or
reply time, up to ten local opening times and, for a conversation, the distinct days of the last 14 it was opened on,
the lead's exception to Law 14; written when a conversation becomes the window's conversation, not a preview from
search, and when a person's profile or direct conversation opens; read for a list of names by primary key, and for the
most used through an index on the newest opening, limited to the last 90 days, beyond which an opening weighs nothing),
`recent_search` (O6: one row per distinct query text with its last run, the newest five kept; the setting "Remember
recent searches" lives in the account's settings, not here, so an unreadable search file never turns it back on) and
`move_conversation` (search-spec-proposal.md#the-search-engine-contract: the move's starting set and its progress, one row per conversation the store
held when the move started, all written in the move's first transaction on a new file with the walk's start, one past
the newest event of that snapshot, as `below_event` (what arrives later is the live path's) and its walk events below
it as `to_move`; then, in the transaction of each batch with its records and `buildCursor`, the store's event number
its walk continues below and the walk events handed over added to `moved`, which reaches `to_move` as the walk ends
unless events were evicted or redacted meanwhile; `done` is 0 until the walk finds nothing below its position, and
then the `search_meta.moveBatch` of the batch that found it. Once every row is done, the move requests a passive
checkpoint if needed and records the current file's salt in the account store once `checkpointedMoveBatch` reaches the
last batch. A reader that pins the log leaves the finish for another step. A relaunch can finish from the committed
rows. The per-conversation gate reads `done > 0`. A
conversation with no row was first seen after the move started and counts as moved, so a restart never walks it again
and never holds a scope back; "Still preparing search: N%" is the documents moved over the documents to move, both in
the file. A new file starts with it empty; in version 1's creation because no build given out, build 11 included, has
any code that creates the search file). It is
created, before its tables, with `page_size = 4096`, the 28 reserved bytes, `journal_mode = MEMORY`,
`auto_vacuum = INCREMENTAL` and `journal_mode = WAL`, in that order (`SearchFileModule.creationSettings`, 2.8.1): free
pages go back in chunks of `incremental_vacuum`, and `VACUUM` is never run on it. A connection that attaches it sets
`search.synchronous = NORMAL` and `search.cache_size = -32768` (`SearchFileModule.attachedSettings`); the background
checkpointer follows its log with a pass of its own when its writer attaches it (`SearchCheckpoint.attach`), the WAL
hook naming the database each commit wrote (`WALSchema`), and after each pass adds the file layer's count of sealed
writes to `search_meta.sealedWrites` (2.8.4).
The tokenizer and the function `fabric_instances` (each match's phrase, column and position) are FabricSQLite's
`FTS5Bridge`; `MatchPlan` (FabricSearch) writes the MATCH expression and turns instances into grades and closeness.

---
## 4. Projections

### 4.1 Execution inside one transaction

`FabricStore.ProjectionRegistry` implements backbone 2.3. Execution order
inside `FencedWriter.write` for a sync batch:

```
for each room in the batch (backbone 2.2 step 5):
    txn.isolated(.room(id)) {
        RoomIngest.apply(roomDelta)                 // primary rows, marks DirtySet
        registry.run(stages: [.perEvent, .perRoom], restrictedTo: .room(id))
    }                                               // a throw rolls back this room only; quarantine + repair (6.9)
registry.run(stages: [.perEvent, .perRoom], restrictedTo: non-room scopes)   // e.g. account-wide marks
registry.run(stages: [.crossRoom, .deferredMarks])  // ledger (PN), list order, space graph, search
```

| Rule | Mechanism |
|------|-----------|
| Bounded by dirty scopes | `apply` receives only scopes intersecting its inputs; a projection whose correct output for an account-scope change is O(account) (push rules changed, ignored users changed) writes work marks and sets the uncertainty flag on affected rows instead (4.2, account-scope changes). |
| Stage discipline | A projection reads primary tables and outputs of earlier stages only; `StatementEffect` marks are checked against the registry and a mark into an earlier or same stage throws `projectionOrder` (backbone). |
| Incremental apply, separate rebuild | `apply` is a delta over its dirty inputs, O(changed rows) (backbone 2.3, attack R1-P5): counts add events newly placed after the read position whatever the unread count, and a moved own read position recounts its scope, walking at most down to 1,000 counted events and never the rest of the room's history (11.4); the summary keeps a maintained latest-event pointer (10.3); relations update only the targets of changed relation rows. `rebuild(.room(id))` recomputes from primary data and is used only by repair and the audit. Both are written against one set of per-key formula functions (`UnreadFormula.count(event:)`, `LatestEvent.candidate(_:)`, ...), and the property test `incrementalProjectionEqualsRebuild` drives random batches through both. |
| Production audit | `ProjectionAuditJob` (`appOnly`, runs only when the app has been idle for 5 minutes, one room per hour): computes `digest(.room(id), snapshot)` from primary data on a reader, off the writer, and compares it with the digest of the stored rows; only a mismatch writes: `fault` log, `rebuild` in chunks of at most 2,000 keys with a `room_epoch` check, and a `room_health` row (attack R1-P6). The agent never runs it. |

### 4.2 DC projections

| Projection | Stage | Inputs (backbone `InputKind`) | Output kind | Writes | Formula |
|------------|-------|-------------------------------|-------------|--------|---------|
| `RelationsIndex` | perEvent | timeline, decryption, redactions, outgoing | relations | `event_relation`, `event_thread`, `event_effective`, `reaction_aggregate`, `thread_summary` | Section 8. |
| `RoomSummary` | perRoom | roomState, membership, timeline, decryption, relations, redactions, outgoing, accountData, health | summary | `room_summary`, `member_display` | Section 10. |
| `UnreadCounts` | perRoom | timeline, decryption, receipts, pushRules, membership, redactions, relations | unreadCounts | `room_unread` | Section 11 (needs `relations`, section 22, row 22.2). |
| `RoomListOrder` | crossRoom | summary, unreadCounts, membership, accountData | roomListOrder | `room_list_entry`, `room_user_tag` | Section 10.5. `accountData` at a room carries a change of the ignore list or of the invite permission to an invite whose summary it leaves unchanged; `membership` at a room carries a change of its hold (`held_room`). |
| `SpaceGraph` | crossRoom | roomState, accountData, summary | spaceGraph | `space_edge`, `space_closure` | Section 9.6. |
| `SearchIndex` | deferredMarks | timeline, decryption, relations, redactions, summary, membership | searchCoverage | `search_doc`, `search_fts`, `search_pending`, `search_coverage`, room and people FTS | Section 14.4. |
| `ArrivalProjection` | deferredMarks | accountData, timeline | arrivalJournal | `access_arrival`, `access_arrival_epoch` | AA 8.2: an `account_data` row for each document the commit wrote, and, while the account has no grant, the journal and its epoch deleted. The room events, gaps, settle rows and late highlight decisions are written by PN's ledger pass with its own eligibility (PN 1.7.3), the to-device rows by EI's ingest (CR-W12-93). Not recomputed from primary data: `rebuild` writes nothing. |

Account-scope changes:

| Change | Affected projection | Bounded handling |
|--------|---------------------|------------------|
| Push rules (`pushRules` at `.account`) | UnreadCounts | No recount in the delivering transaction: every room with `unread > 0` gets `certainty |= rulesChanged` and a `recount` job mark (`anyOwner`, chunks of 4 rooms, each recounted up to the 1,000-event cap, rooms with notifications first; 5.5). Events evaluated after the change already use the new rules (backbone 2.2 step 4); only older unread events wait for the job (attack R1-P6). |
| `m.ignored_user_list` | RoomSummary, RoomListOrder, UnreadCounts | `ignored_user` diff gives the changed users; their invite rooms, their DM rooms, the joined rooms they are joined to, the joined rooms where they hold any membership, the rooms whose preview is their event and the rooms where they have a placed main-sequence event newer than the preview (any, when the room has no preview) are marked `accountData` (RoomListOrder rewrites an invite's entry, hiding or showing it; rooms are re-summarised, the latest event found again from the newest item, 10.3; open timelines read again); timelines and reaction counts filter ignored senders at read time, so no event, relation or aggregate rows change; an unignored user's joined rooms get `sync.refreshRoomState` (9.9). |
| `m.direct` | RoomSummary (`directness`) | `direct_entry` diff gives the rooms whose directness changed; a write to a guest's `direct_held` marks its room the same way (9.10). |
| `m.invite_permission_config` | RoomListOrder, NotificationLedger (PN) | Only a change between blocking and not blocking marks `accountData` at the rooms with a `room_invite` row (a scan of `room_invite`, one row per pending invite or knock); the ledger reads the `.account` mark (PN 1.7.8). |
| Global account data used by the list (`m.tag` is per room) | none | |

### 4.3 What DC marks on the change feed

Presentation and PN consume `CommitRecord.changes` (backbone 2.5). DC's
primary writes mark:

| Write | Kind and scope |
|-------|----------------|
| Event stored, placed, moved between sequences, or gap created, filled, changed | `timeline` at `.room(id)`; plus `.event(room, event)` for events whose rendering changed |
| State key replaced | `roomState` at `.room(id)`; `membership` at `.room(id)` and `.user(u)` for member rows |
| Own membership transition | `membership` at `.room(id)` and `.account` |
| Own receipt or read marker stored | `receipts` at `.room(id)` (and `.thread` for threaded receipts) |
| Another user's receipt stored | `othersReceipts` at `.room(id)` (no projection reads it; presentation only, attack R1-P5) |
| Redaction applied | `redactions` at `.event(room, target)` |
| Account data | `accountData` at `.account` or `.room(id)`; `pushRules` at `.account` for `m.push_rules` |
| Outgoing row changed | `outgoing` at `.room(id)` and `.event(room, txn-derived)` |

---

## 5. The durable intent engine (FabricWork internals)

Backbone 4 fixes the contract. This section fixes the engine.

### 5.1 Additional tables (module `work`)

```sql
CREATE TABLE intent_watch (              -- scopes an awaitingObservation intent re-evaluates on
  intent_id  BLOB NOT NULL,
  scope      TEXT NOT NULL,              -- DirtyScope encoding
  kind       TEXT NOT NULL,              -- InputKind case name
  PRIMARY KEY (intent_id, scope, kind)
) STRICT, WITHOUT ROWID;
CREATE INDEX intent_watch_scope ON intent_watch (scope, kind);

CREATE TABLE intent_transmission (      -- version 3: whether a request of a frozen intent may have left (backbone 4.4)
  intent_id  BLOB    PRIMARY KEY,
  state      INTEGER NOT NULL CHECK (state IN (0, 1))  -- 0 clear: nothing left; 1 armed: a request started, not ended
) STRICT, WITHOUT ROWID;                 -- no row: a request may have reached the server, or nothing is frozen

CREATE TABLE intent_bound (             -- version 4, 5: how long a live bounded intent has waited (IntentBoundMark)
  intent_id  BLOB    PRIMARY KEY,
  since_ms   INTEGER NOT NULL,           -- this Mac's wall clock at the act or the last Send Now: the upper check across a restart;
                                         -- a typing notice's newest announced state
  waited_ms  INTEGER,                    -- v5: the wait at the mark, on the machine's continuous clock; NULL in a v4 row
  boot       BLOB,                       -- v5: kern.bootsessionuuid of mono_ms
  mono_ms    INTEGER,                    -- v5: the continuous clock since boot at the mark (counts sleep, never set)
  read_ms    INTEGER                     -- v5: the wall clock at the mark
) STRICT, WITHOUT ROWID;                 -- no row: the engine writes one the first time it looks (an intent from before v4)
-- Within a boot the wait is waited_ms plus the continuous clock since the mark; the homeserver's clock and the wall clock
-- play no part. Across a restart: waited_ms, plus the wall clock from read_ms to this boot's start when that is between
-- zero and a week (time off counts), plus this boot's continuous time, never more than the wall clock since since_ms.
-- The engine writes the mark again at its first look in another boot and every five minutes while the intent waits for
-- the path; a v4 row is given a wait once, at most five minutes short of the bound, so the upgrade holds nothing.

CREATE TABLE job_mark (                  -- durable work marks of deferred jobs not owning a dedicated table
  job       TEXT    NOT NULL,            -- JobName
  item      BLOB    NOT NULL,            -- job-defined key
  priority  INTEGER NOT NULL,
  PRIMARY KEY (job, item)
) STRICT, WITHOUT ROWID;
```

`intent_dependency` rows are deleted in the transaction that records the
dependency's success; a dependent is runnable when it has no dependency rows.
A failed or cancelled dependency parks its `mustSucceedFirst` dependents with
`dependencyFailed(id)` in the same transaction.

### 5.2 Scheduling

```
loop (IntentEngine actor, owner only):
  runnable := intents with state = pending, no dependency rows, not waiting for a retry instant,
              and, for serial lanes, lane head (lowest lane_seq whose state is not succeeded/cancelled)
  a parked or failed head blocks its lane (C54); independent intents never block each other
  start local steps immediately (each is one fenced transaction, highest priority after sync batches)
  start remote steps up to the per-class limits:
      room lanes 1 per lane, 6 concurrently per account; sharedDocument 1 per lane; accountSecurity 1;
      independent 4; maintenance 1
  wait for: a step outcome, a ChangeFeed record (runnable set may change), a retry instant (ContinuousClock),
            connectivity or credential change, cancellation
```

Runnable intents start in creation order (`created_commit`, then intent ID)
until the slots are full, except that a kind may rank its own intents
(`IntentKind.startOrder(in:)`, read in the scheduling snapshot whenever the
kind has live intents, CR-W0-12): `.ranked(ids)` puts the kind's live intents
in that order within the places they hold in creation order, intents the list
leaves out first, so no kind ever moves ahead of another. Without it, a kind
whose urgency lives outside its rows would have the slot limits pick which of
its intents run by age: `sync.notificationGapFill` ranks by `GapPriority`
(7.4), so a two-member room's fill created late still starts before the group
rooms' fills created earlier (PN-S48).

Retry instants are kept in memory, computed from the persisted `attempts` and
`last_failure` by `RetryPolicy.decide` (backbone 4.6); after a restart or
handover they are recomputed from the new process's clock with attempts reset
(backbone 4.6 "attempts reset ... on ownership acquisition").

A scheduling snapshot the engine cannot read (storage trouble, backbone 5.2)
is read again after a backoff, or at the next event if one comes first: the
`mustSucceed` backoff of the reads failed in a row (2 s, 4 s, ... up to
300 s, never giving up), with one timer at most, cancelled by a read that
works. Without it an intent due now, an owed observation check or the
read-back of a passed deadline would wait for an unrelated event.

### 5.3 Remote steps

| Phase | Action |
|-------|--------|
| Before | The step's request bytes are in the committed payload (backbone B3). The engine reads the payload in a reader snapshot; it never holds a transaction. |
| Issue | `IntentKind.runRemote` with the payload; one request through `RequestSender` with the kind's rate class. |
| Success | `FencedWriter.write(.intent(id, trace))` calls `record`; the result (`next`, `awaitObservation`, `succeeded`, `park`, `failed`) is applied in that transaction, with its projection effects (for example the `outgoing` row turning `sent`). |
| Failure | `RetryPolicy.decide` with the step's `RequestIdempotency`; `verifyThenRetry` runs `verify` first; `alreadyDone` from `interpret` records success. The attempt count and failure class are written in a bookkeeping transaction (`StatementEffect.bookkeeping`) except when the decision changes visible state (park, fail), which is a normal transaction. |
| Ownership lost | `LoopExit.ownershipLost`; nothing is written; the next owner resumes from the committed step. |

### 5.4 Observation

An intent entering `awaitingObservation` writes its `intent_watch` rows. On
each `CommitRecord`, the engine looks up watches by scope and calls
`isObserved` for each matching intent on a reader snapshot at or after that
commit (a check already in flight when the commit arrives may hold an older
snapshot, so the intent is checked once more after that check ends). A check
that hits storage trouble is checked again after its local backoff (backbone
5.2), one local attempt further on after each check that fails and back to
the first after a check that reads; an intent has one such retry at most,
which a check a matching commit starts replaces and the deadline drops, each
cancelling its timer. `isObserved` runs only on that reader snapshot:
`observed` is recorded in a write transaction that checks the row is still
awaiting observation at the same step, in a payload version this build reads,
and does not call `isObserved` again (monotonic effects keep the snapshot's
answer true). The deadline (`Verification.observation(deadline:)`) runs on
`ContinuousClock` from the moment the engine started watching in this
process; at the deadline the kind's `verify` read-back decides. The read-back
starts at the first local attempt, whatever the checks before it met, and a
read-back that hits storage trouble reads back again after its local backoff:
the deadline has passed, so it never starts a new observation round.

### 5.5 Deferred jobs

```swift
/// Durable, chunked background work that drains work marks (backbone 4.1).
package protocol DeferredJob: Sendable {
    /// Stable name used for marks, logs and `CommitOrigin.job`.
    static var name: JobName { get }
    /// Which owner may drain it.
    static var drainPolicy: DrainPolicy { get }
    /// Scheduling class relative to other jobs.
    static var priority: JobPriority { get }
    /// Reads the next chunk's inputs from a snapshot; no transaction is held while it runs.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning
    /// Off-transaction work for the chunk (tokenisation, decryption fan-out, network reads); may be empty.
    func compute(_ plan: JobChunkPlan) async throws(JobFailure) -> JobChunkResult
    /// Applies the chunk inside one transaction, checking staleness first; the chunk is as large as the job's count
    /// bound allows (below), never as a time allows.
    func commit(_ result: JobChunkResult, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome
    /// Runs once the transaction in which `commit` applied `result` committed, never after one that rolled back;
    /// the default does nothing (backbone CR-W8-9).
    func committed(_ result: JobChunkResult)
}

/// Whether a job has work.
package enum JobChunkPlanning: Sendable {
    /// The next chunk to compute and commit.
    case chunk(JobChunkPlan)
    /// No marks remain.
    case drained
}

/// What one chunk achieved.
package enum JobOutcome: Sendable, Equatable {
    /// Work applied; more may remain.
    case progressed(processed: Int)
    /// The inputs changed since `prepareChunk` (room epoch, content version); nothing written (backbone 6.3).
    case discardedStale
    /// No marks remain.
    case drained
}
```

| Job | Policy | Priority | Marks | Trigger |
|-----|--------|----------|-------|---------|
| `bootstrap` (6.5) | `appOnly` | 1 | `bootstrap_plan` | marks |
| `repairRoom` and `notificationGapFill` run as intent kinds (6.9, 7.4), not jobs, so the agent executes them | | | | |
| `searchIndex` (14.4) | `appOnly` | 3 | `search_pending` | marks |
| `searchVerification` (14.8) | `appOnly`, app idle 5 minutes | 6 | cursor | weekly |
| `recount` (4.2) | `anyOwner` | 2 | `job_mark` | marks |
| `gapPrefetch` (7.4, rooms with unread activity) | `appOnly` | 2 | `job_mark` | marks; stops per room once 1,000 counted events lie after the gap or the gap closes, and skips gaps with an open `sync.notificationGapFill` (attack R1-P4) |
| `compaction` (16) | `anyOwner` | 5 | `job_mark` of forgotten rooms; everything else scans | every 20,000 commits, when the store exceeds its budget and has grown by at least 5% since the last compaction that could not bring it under budget (16, attack R2-PERFORMANCE-07), or when a forgotten room waits; never on a timer (backbone 9.1 agent idle rule) |
| `projectionAudit` (4.1) | `appOnly`, app idle 5 minutes | 6 | cursor | one room per hour while the app runs |
| `carryHeld` (9.10; member owners only) | `appOnly` | 3 | `carried_from` (a retired guest store of the user without a row) | once the first skeleton has committed |
| data migrations (2.6) | `anyOwner`, chunks of the items each job declares, within the agent's memory caps | 1 | `migration_job` | marks; each job declares its `DataJobReadiness` (2.6) |

Every chunk is bounded by a count, never by a time (docs/TESTING.md rule 4): what one transaction may touch is fixed
by the job, so a chunk's work and its crash points are the same on a slow and a fast machine, and a chunk ends where
the count says in every run. The counts and the tests that pin them: `searchIndex` 4 marks a chunk and a back-fill
of 200 documents (`SearchIndexTests/theBackFillChunkIsTwoHundredDocumentsAndNeverFewerThanOne`), 64 documents inline
per transaction with the rest left to the job (`SearchIndexTests/batchOverTheInlineCapIsFinishedByTheJob`);
`compaction` 200 events or 500 rows a chunk (`CompactionConstantsTests/productionPolicyHoldsTheNumbersOfDC16`,
`CompactionChunkWorkTests/everyCompactionChunkHandlesAtMostThePolicysRows`,
`EvictionTests/evictionLargerThanAChunkRunsInChunksOfThePolicysEvents`); the projection audit's `rebuild` and the
repair chunks 2,000 keys (`ProductionBoundsTests/repairChunksAreTwoThousandKeys`); the latest-event full scan 500 items
(`ProductionBoundsTests/timelineAndPollBoundsAreTheDocumentedValues`); data migrations the items each declares (2.6);
PN's `notify.prune` 500 rows of each table (`GenerationTests/defaultPruneKeepsTenThousandDecisionsAndCommitsInChunksOfFiveHundred`,
PN 1.7.1); EI's `e2ee.redecrypt` 100 events (`BatchLimitTests/redecryptionDefaultsToOneHundredPerChunkAndInlineDecryptionToTwoHundredEvents`).
The eviction walk's 16 rooms a chunk, `recount` (4
rooms), `searchVerification` (100 samples a chunk, 1,000 a run), `sync.roomListRekey` (200 rooms) and the directory
rebuilds (200 rooms or members) hold theirs as constants of the job that no test pins yet (CR-W13-123). The 50 ms
per chunk of backbone 9.1 is a reported target (17).

A job whose chunk changes state outside the store (an open file, the outcome
reported to the user, `e2ee.importKeys`) changes it in `committed`, never in
`commit`: the writer can still roll the transaction back after `commit`
returned (a lost fence, a failing projection, an I/O error), and state changed
in the body would then describe writes that never happened.

Priority across all writes: sync segment transaction, then command import,
then intent local steps and recordings, then job chunks by job priority. A job
chunk never starts while a sync segment is waiting for the writer.

A drain whose task is cancelled (the owner yields or tears down, backbone 3.3)
finishes the chunk in hand, whose transaction commits or rolls back whole, and
starts no other: the marks stay for the next owner, so a yield waits for one
chunk of its count bound (`JobDrainTests/cancelledDrainStopsAfterTheChunkInHand`), never for the rest of an `anyOwner` backlog (`recount`,
notification work, re-decryption, backup upload) left by a large catch-up
(backbone 9.1 handover budget). A yielding owner cancels the drain, with the
intent engine, when it stops the reconciler's loop, before the reconciler's
last pass (PN 1.3.2), so that pass never shares the one reader and the writer
with the backlog.

### 5.6 Command import

The importer skips any `command_id` already in `imported_command` and writes
that tombstone in the import transaction (backbone 4.2), so a command can never
create work twice, even after its intent succeeded and was deleted (attack
R1-IC-10). `CommandHandler` (backbone 4.3) for each DC command kind creates
intents, the `outgoing` row of room-scoped kinds and, for coalescing kinds
(receipts, read markers, typing, presence), upserts the desired value into its outbox
table (`receipt_outbox`, `typing_outbox`, `presence_outbox`) and inserts the intent with `ON CONFLICT DO NOTHING` on its idempotency
key, so one pending intent per key exists and always sends the newest desired
value (11.5, 12.1). Every command carries `CommandOrigin` (`.ui`,
`.notificationResponse(NotificationIdentifier)`, `.agent`; backbone 4.3 is the
one definition), kept on the intent payload; when an intent with `.notificationResponse` parks or fails,
the recording transaction marks `outgoing` at the room so PN's ledger raises
its `responseNotSent` alert (PN 1.7.3).

Version skew (attacks R2-INTEGRITY-08, R2-INTEGRITY-11):

| Case | Rule |
|------|------|
| A command kind or payload version this build does not know (written by a newer build of the other role) | Not imported: the row stays in the inbox with no tombstone and no intent; the importer stops that row's lane at it, so later rows of the lane keep their order behind it; other lanes and independent commands continue (backbone 4.2). The newer owner imports it in order. The echo shows "waiting" from the inbox row. Nothing is parked, so nothing needs unparking after an update. |
| Intent rows of a kind, step or `payload_version` this build does not know (attack R3-INTEGRITY-10) | Never run or written by this build, not even its attempt count; a serial lane whose head is such a row waits in this build only, and a dependent waits. Every DC kind writes its current `payload_version` and bumps it whenever its payload or steps change (for example the custody watermark `transmit` awaits, 12.4), and every build keeps the decoders of each version it can meet; `IntentFixtureTests` decode a fixture of every released kind and version (backbone 4.2). A failed or cancelled intent never blocks a new one with the same idempotency key (backbone 4.2 `intent_live_key`). |
| A command written by an older build | Always accepted and imported: the inbox pins `min_writer_build` at 0 (backbone 3.8), each row carries `kind` and payload version, and every build keeps decoders for every kind and version written by builds it can still meet. `CommandFixtureTests` decode a fixture of every released kind and version. So a notification reply typed into an old agent process is in the power-safe inbox immediately, under its `command_id`, and the tombstone makes its import exactly once; there is no side table and no second import path. |

---
## 6. Sync engine

### 6.1 Protocol: classic `/v3/sync` only

Fabric uses `GET /_matrix/client/v3/sync` with `use_state_after=true` for the
acknowledging stream in both processes (backbone 2.6) and for the
non-acknowledging bootstrap chunks (6.5). Simplified sliding sync (MSC4186)
is not used.

| What sliding sync would offer | How Fabric obtains it with classic sync |
|-------------------------------|------------------------------------------|
| A room list ordered by server recency before the account is loaded | The skeleton sync (6.5) returns every room's latest event in one small response; the list is ordered from it and then by commit order (10.4). |
| Windowed, resumable initial load | One initial sync for every pending room's snapshot after the skeleton, applied room by room, each room's progress committed (6.5). |
| Per-room `required_state` and timeline limits | Skeleton state types, chunk filters, and per-room `GET /state`, `/messages`, `/members` reads. |
| Room subscriptions to make the open room live | The single stream already carries every room; the open room's gap is filled by pagination (7.4). |

Why not use it, even for bootstrap:

| Reason | Evidence |
|--------|----------|
| It is a second protocol with its own acknowledging path: the to-device extension deletes to-device rows up to its own `since` (D13). Fabric's guarantee "only the committed `since` acknowledges" would have to cover two token types and sticky per-connection extension state. | C19, C55 (a merely contacted proxy consumed to-device), D13 |
| Server-side connection state (`pos`, sticky lists, expiry) produced its own family of failures: duplicated responses per `pos`, `M_UNKNOWN_POS` loops, rooms never sent after leave and rejoin, required-state changes ignored. | sync report mode 12, room-list R10, server report mode 11 |
| It is not part of Matrix v1.19, and Fabric must work with any v1.19 server; the classic path is required anyway, so sliding sync could only be an extra path (Law 18). | REQUIREMENTS 6 |

Measured, for the decision after the finish date (2026-11-13, `SlidingSyncProbeReportTests`, a report suite):
the first room list costs a Synapse on PostgreSQL this, in server time alone, the classic skeleton being Fabric's own
`skeleton(.initialLogin)` filter and the sliding page the 60 most recent rooms with the same state types and one
timeline event (`POST /_matrix/client/unstable/org.matrix.simplified_msc3575/sync`). Each cell is one request on a
freshly started server, then the median of three on the same server; the Mac was busy with other test runs.

| Account (50 encrypted rooms of 150 members) | Classic skeleton, cold / warm | First sliding page of 60 rooms, cold / warm |
|---|---|---|
| 500 rooms | 12.7 s / 5.3 s, 1.37 MB | 1.1 s / 0.27 s, 0.16 MB |
| 2,000 rooms | 29.7 s / 21.7 s, 5.35 MB | 0.7 s / 0.20 s, 0.16 MB |

The sliding page costs the same at any account size; the skeleton grows with the account, and Fabric's apply of it
(9 to 22 s from the answer to `initialized` in a debug build for 500 rooms) comes on top. Synapse 1.165 and tuwunel
1.9.3 both serve the endpoint and advertise `org.matrix.simplified_msc3575` in `/versions`.

What a correct use would take, without the acknowledging problems above: sliding sync for the first sync only. The
classic stream starts from an initial sync whose filter names no room (`room.rooms = []`, D2), which Synapse answers
without computing any room, so its `next_batch` is the position the classic stream continues from and the only one
that acknowledges; no sliding-sync extension is requested, so nothing else ever touches to-device rows (C19, C55,
D13). The room list comes from one sliding list (`ranges` in pages of the room list's size, `timeline_limit` 1,
`required_state` the summary types with `m.room.member` as `$LAZY` and `$ME`), each page converted to the same
`RoomDelta`s a skeleton segment produces and applied with `summaryTypes` coverage, planning each room in
`bootstrap_plan` in the server's order; the snapshots then come either from today's one classic chunk or from room
subscriptions with the snapshot's state and timeline, applied by the bootstrap job under the same stream-wins and
overlap rules, since a sliding answer acknowledges nothing. An opened room may be subscribed first. The app would
choose it when `/versions` lists `org.matrix.simplified_msc3575`, remember that per server, and fall back to the
classic skeleton on 404, `M_UNRECOGNIZED` or any refusal; the agent keeps the classic path. Estimate: 6 to 8 days at
the median for the first sync alone (request and answer types in FabricAPI, the converter to `RoomDelta`, the
server-order planning, the choice and its fallback, contract tests on both servers), a bad case of 12 to 15 (how
faithfully tuwunel implements required state and lazy members is unknown); replacing the stream itself, with its
own position, expiry and extensions, 20 to 30 days and a bad case of 45.

The sync layer's contract (ordered batches, durable position, explicit gaps,
explicit continuity loss) is protocol-independent in its types
(`NormalizedBatch`, `RoomDelta`), so this decision is local to `SyncEngine`
and the normaliser.

### 6.2 Filters

Filters are sent inline (the `filter` query parameter carries the JSON), never
uploaded with `POST /user/{userId}/filter`: an uploaded filter is server-side
state that a server can lose (database restore, migration), and its loss
would silently change delivery. `FilterSpec` is a typed value; its JSON is
produced by FabricJSON once per spec and cached.

| Filter | Used by | Definition (JSON) |
|--------|---------|-------------------|
| `live(.app)` | app's acknowledging stream | `{"room":{"timeline":{"limit":20},"state":{"lazy_load_members":false},"ephemeral":{},"account_data":{}},"presence":{},"account_data":{}}` |
| `live(.agent)` | agent's acknowledging stream | as `live(.app)` but `"presence":{"types":[]}` and `"ephemeral":{"not_types":["m.typing"]}` (backbone 2.6) |
| `skeleton(.initialLogin)` | first request of a new store (6.5) | `{"room":{"include_leave":true,"timeline":{"limit":1},"state":{"types":["m.room.create","m.room.name","m.room.avatar","m.room.canonical_alias","m.room.topic","m.room.encryption","m.room.tombstone","m.room.join_rules","m.room.history_visibility","m.room.power_levels","m.room.member","m.space.child","m.space.parent","m.room.server_acl","m.room.policy"],"lazy_load_members":true},"ephemeral":{"types":[]},"account_data":{}},"presence":{"types":[]},"account_data":{}}`; `include_leave` lists left rooms, so the store learns the rooms the list holds after a removal or a ban (6.5, 10.5) |
| `skeleton(.afterContinuityLoss)` | first request after a continuity loss on an existing store (6.8) | as `skeleton(.initialLogin)` but `"ephemeral":{"types":["m.receipt"]}`, so the user's receipts from the lost window reach the store in the same response and the ledger's reduction suppresses what was read elsewhere (attack R1-B3); the response is applied in segments like any other (backbone 2.2) |
| `snapshot(rooms)` | bootstrap chunk of at most 25 rooms (6.5) and multi-room repair | `{"room":{"rooms":[...],"timeline":{"limit":20},"state":{"lazy_load_members":true},"ephemeral":{"types":["m.receipt"]},"account_data":{}},"presence":{"types":[]},"account_data":{"types":[]}}` |
| `everyRoomSnapshot` | bootstrap chunk of more than 25 rooms (6.5) | as `snapshot(rooms)` without `rooms`: the server answers every joined room and the job applies only the chunk's (a request line naming hundreds of rooms outgrows what proxies accept) |

No filter restricts timeline or state event types for the acknowledging
stream, so a filter change can never hide events from the shared position.
`sync_position.filter_digest` is SHA-256 over the delivery-relevant fields
(`rooms`, `not_rooms`, `types`, `not_types`, `senders`, `not_senders`,
`contains_url`, `include_leave` of timeline and state); a build whose live
filter digest differs from the stored one performs a continuity reset (6.8)
before its first request. Changing `limit` or `lazy_load_members` does not
change the digest. Incremental requests never lazy-load members (backbone 2.6):
with `state_after` (or legacy `state`) and lazy loading off, the spec requires
every membership change between `since` and the end of the timeline in the
delta, also when the timeline is limited, so member coverage survives gaps
(6.7, attack R1-P10); only the skeleton and bootstrap chunks lazy-load. The
price is designed for: a join can deliver a complete member list in one room
delta (D22), applied in state parts (6.4); and a room whose member list was
never complete never receives the unchanged member events of its senders, so
those are resolved on demand (9.3, attack R2-PERFORMANCE-02).

### 6.3 The engine

```swift
/// The owner-only loop that advances the acknowledging stream (backbone 2.6, 6.4).
package actor SyncEngine: SupervisedLoop {
    /// Created only with the account's writer, which proves ownership (backbone 3.4).
    package init(writer: FencedWriter, readers: ReaderPool, sender: any RequestSender,
                 crypto: CryptoIngest,  // its `decryption` serves the prepare stage, redaction step and eviction chunk
                 role: ProcessRole, clock: TimeSource, signals: SyncSignals)
    /// Runs until cancelled or a typed exit.
    package func run(liveness: LivenessReporter) async throws(LoopExit)
}

/// What the engine is doing; published to presentation and the watchdog (Law 15).
package enum SyncActivity: Sendable, Equatable {
    /// Waiting for the server inside a long poll.
    case polling(SyncPhase)
    /// Applying a received batch.
    case applying
    /// Waiting before the next request.
    case backingOff(BackoffCause)
    /// Cannot proceed until something outside the engine changes.
    case blocked(SyncBlocker)
}

/// Which request the engine is in.
package enum SyncPhase: Sendable, Equatable {
    /// The skeleton request of a new stream.
    case skeleton
    /// An incremental request from the stored position.
    case incremental
}

/// Why the engine waits.
package enum BackoffCause: Sendable, Equatable {
    /// A classified request failure under `RetryPolicy`.
    case failure(FailureClass)
    /// Responses returned immediately without advancing the position (6.3 guard).
    case nonAdvancing(consecutive: Int)
    /// The document could not be parsed; counts identical failures.
    case unreadable(consecutive: Int)
}

/// External conditions that stop the engine.
package enum SyncBlocker: Sendable, Equatable {
    /// No satisfied network path.
    case offline
    /// Credentials are being refreshed or the session ended (EI).
    case credentials(CredentialWait)
    /// Storage cannot be written.
    case storage(StorageHealth)
}

/// Freshness of the store relative to the server, shown with every list and timeline (timeline mode 11, STARTUP-06).
package enum StreamFreshness: Sendable, Equatable {
    /// A response was applied in full, so the stored position is the server's latest answer, and the homeserver still
    /// answers: a lost path or a homeserver the coordinator cannot reach is `offline` at once (CR-W13-169).
    case live
    /// Not yet current: an engine run over a loaded store has not applied its first response yet, or the units of a
    /// response after a gap in ownership or wakefulness are being applied.
    case catchingUp(since: CommitSeq)
    /// No satisfied path, or no answer from the homeserver while the path is up (ES 1.3.7 `serverUnreachable`). A
    /// homeserver that answers with errors is server trouble, never offline.
    case offline
    /// No batch has ever been committed for this account.
    case neverLoaded
}
```

Who reports freshness (CR-W13-164). The engine reports `neverLoaded` before each request until the skeleton's
final segment commits; for a loaded store, `catchingUp(since:)` the snapshot's commit at the start of each run (an
acquisition, or the watchdog's restart of a silent loop), since nothing yet says the stored position is current;
`catchingUp(since:)` the commit at issue while a response with a catch-up window is applied (`continuous` beyond
twice the poll timeout plus 15 s, or `unobserved`); `live` once any response is applied in full, whatever its request
(the skeleton, the immediate request after an acquisition, a wake or a reconnect, or a long poll); and `offline` when
it backs off from connection failures, from the third in a row. The engine cannot see the other causes of
`offline`: with no satisfied path its request waits at the coordinator's connectivity gate without failing (ES
1.3.1), and the first two connection failures in a row are retried at once. Whether the homeserver
answers at all is the coordinator's connectivity model (ES 1.3.7), which counts the connection-level failures of every
request to it (a connect timeout, a refusal, a reset, a DNS or TLS failure, a first byte that never came) and says
`serverUnreachable` after two in a row while the path is satisfied, `online` at any HTTP answer (CR-W13-169). So each
lease's `AccountFreshness` (FabricRuntime, PN 1.3.5) folds the engine's reports, its health, its committed units, the
process's path (`ProcessConditions`) and the coordinator's connectivity of the account's homeserver
(`RuntimeNetwork.connectivity`) into one `StreamStanding`: `noPath` with no satisfied path, and from the coordinator's
`pathUnsatisfied` through the `unknown` of the path's return until its next answer (the reconnect follows the network
epoch 2 s later), read in the coordinator's own order, since the lease's two followers may deliver the path and the
connectivity in either order; `serverUnreachable` while the coordinator says so, or while the engine backs off from
fast connection failures with no sign of an answer since (the coordinator's `online`, a health the engine reports, a
committed unit, the engine's next report); otherwise `answering` with the engine's last report, or `serverTrouble`
beside it while the engine's health is `serverTrouble` (three `/sync` answers in a row that were 5xx, rate limits or a
4xx with no narrower meaning). Any HTTP answer proves the homeserver reachable, so an answer is never `offline`, the
first after an outage included: a 503 after a lost path or after fast connection failures shows the engine's last
report, and server trouble beside it from the third (CR-W13-169). The answering standings carry `ReachableFreshness`,
every `StreamFreshness` but `offline`, so only the two offline standings can read it; both read `offline` in every
list and timeline; unreadable responses and a resource limit are answers, shown by the health surfaces. The lease
outlives its engine runs (a watchdog restart, a loop restarted after `sessionEnded` or `storageUnavailable` builds a new
engine), so each run reports its health from scratch: once per change, and `healthy` as soon as it has indexed a server
answer, before any of its units commits, whatever an earlier run reported. A run after one that left server trouble
therefore clears it (and the watchdog's unreadable responses) as soon as the server answers, and a storage fault while
the answer's units commit (a full disk, I/O, a busy store) is the store's banner, never the server's: the engine
attaches `serverTrouble` only to the backoffs its refusing answers cause, and an indexed answer ends their streak.
`AccountFreshness` reports each change to the environment's `FreshnessReporting`: the app's `FreshnessBoard`
(FabricPresentation, ES 1.8.3), nobody in the agent and the test host. Before the first frame the app composition
seeds each opened account with what its store alone shows (`StoredStream`: `neverLoaded`, or `catchingUp` since the
commit it read), never over a value the runtime already reported, so a launch never shows stored data as current.

Loop, one iteration:

| Step | Action | Notes |
|------|--------|-------|
| 1 | Read `sync_position` in a reader snapshot. | Never cached across commits (backbone 2.6). |
| 2 | Build `SyncRequest`: `since` (absent in `awaitingSkeleton`), filter (skeleton kind or live for the role), `use_state_after=true`, `timeout` = 30,000 ms (0 for the first request after acquisition, wake or connectivity regain, and for the skeleton), `set_presence` = the presence the user chose, read from `presence_outbox` in the same snapshot as the position (app; `online` until the user chooses, `sync.presence` in 12.1, CR-W6-10; an `online` choice is sent as `unavailable` while the person is away from the Mac: 10 minutes without keyboard or pointer input, a locked screen or a sleeping Mac, `PresenceAttendance`, PN 1.3.6) or, in the agent, `unavailable` for an `online` choice and the choice otherwise (the agent never makes the user appear online), `issuedAtCommit`. | |
| 3 | Issue on the coordinator's sync lane (ES 1.2.1): `timeout > 0` uses `TimeoutProfile.longPoll(serverTimeout:attempt:)` (first byte within `timeout` + 15 s at attempt 0); `timeout = 0` and the skeleton use `TimeoutProfile.computed(attempt:)` (first byte within 120 s, doubling per consecutive first-byte timeout of this request kind up to 15 minutes, reset by any success), because tuwunel computes the whole response before its first byte (backbone F21); after the first byte, idle 60 s, no total deadline while bytes flow. A long poll whose first byte did not arrive within its deadline is repeated from the same `since` as a long poll with the next attempt, whose first-byte deadline is `timeout` + 120 s × 2^(attempt − 1), capped at 15 minutes: the server may be computing something large (a join of a huge room, D22), but until a byte arrives nothing distinguishes that from a black-holed connection, so the repeat keeps the long-poll class for network epochs, yields and health (cancelled for every epoch cause and at a yield, its waiting counted toward `syncStalled`, PN 1.10.2) and only its deadline grows (attacks R2-PERFORMANCE-01, R3-PERFORMANCE-01). The body spills to `staging/spill/sync.json` above 4 MiB (backbone 2.1), deleted after the final segment commits. | C52, C82, attack R1-P1 |
| 4 | Compute the `ObservationWindow` (backbone 2.3): `continuous(span)` when the previous response that produced `since` was received by this engine instance (span = this receipt − that receipt on the process's continuous clock, `TimeSource.continuousNow`, backbone 3.7); otherwise, when the position's row holds the machine receipt of that response (`received_boot`, `received_ns`: the boot session and the machine's continuous clock since boot, written by the final unit with the token, `MachineReceipt`) and this receipt is stamped in the same boot session and not earlier, `continuous` with the distance between the two receipts, whichever process received the earlier one (BB CR-W13-4); else `unobserved`. The continuous clock (`mach_continuous_time`) is one clock for every process of the machine and counts sleep, so that distance bounds every event's wait as the window of one instance does; a reboot restarts it, so another boot session (or a stored receipt ahead of this one) leaves the window `unobserved`, and a continuity loss clears the receipt with the token. Without it every owner change was `unobserved`, and a handover's events were live only by an `unsigned.age` a server may leave out (W13.1's `spec-minimum` sweep). Index the body Index the body (pass 1: byte ranges of every top-level section, every room and each room's state array, D21), then parse, normalise and prepare per segment and per state part (6.4), head sections first. | attacks R1-IC-03, R1-B4, R1-P14, R2-PERFORMANCE-10 |
| 5 | For each segment in order: `FencedWriter.write(.syncBatch(trace, kind, segment, position: digest))` (the request's `SyncPositionDigest`, backbone 2.3) with the order of backbone 2.2 and 6.4; `positionMoved` drops the response and re-reads. Between segments the engine checks the stop it holds. A stop for `terminating`, `loggingOut` or `fenced` takes effect at that boundary (the next owner re-requests from the same `since` and re-applies idempotently, backbone 2.2). A yield (`requested`, or the standby check of backbone 3.3) never stops a response that is being applied, since its bytes have arrived: the engine finishes it through the final segment and then releases. A yield that arrives while the request has received no byte cancels the request at once, whatever its profile (backbone 3.3). The head counts as a byte, as for the coordinator's own cancellation: the engine asks its byte source (`ResponseByteSource.hasResponseBytes`) when the yield arrives, never only its published body counts (CR-W9-16). | attacks R1-P3, R3-PERFORMANCE-04 |
| 6 | Non-advancing guard: if `next_batch == since`, the response carried no data and it returned in under 1 s although `timeout > 0`, count it; from the third consecutive one, back off 1 s doubling to 60 s; reset when the position advances or a poll actually waits. | sync report mode 8, C75 |
| 7 | Report liveness to the supervisor (PN) after each committed segment and each completed request; the coordinator reports received response bytes for the request's trace as they arrive (backbone 6.4), so a slow download counts as progress. | backbone 6.4, attack R1-P2 |

Sync-specific interpretation of `NetworkFailure` (on top of backbone 5.1):

| Response | Decision |
|----------|----------|
| `connectivity` | With no satisfied path the coordinator's gate holds the request instead of failing it (ES 1.3.1). A network epoch's cancellation (`networkChanged`) is retried at once and not counted. A connection failure that waited out the request's whole first-byte deadline (a long poll never answered, a connect that never completed) is retried at once with a longer deadline and not counted, since that deadline is already its pace. Every other connection failure counts, however long it took (a refusal in a second, a certificate failure in two): the first two in a row are retried at once, so the coordinator's `serverUnreachable` comes as soon as two have failed; from the third, back off under `RetryProfile.userVisible` (2 s doubling to 60 s, `RetryPolicy.backoff`), `blocked(.offline)`, so neither a connection that fails at once nor one that fails after a second or two is retried in a loop. The streak ends at a success or an indexed answer, and when the runtime asks for a retry (`SyncStopSwitch.retrySoon()`: the path returns after being lost, its primary interface changes, the Mac wakes, or the person brings Fabric forward) and the engine admits it: at most one a minute (`RecoveryResets`, backbone 4.6), which ends the pause at once and starts the streak again; a request within the minute changes nothing. The bootstrap job's pause after a failed chunk (`maintenance`, up to an hour) ends the same way. No health: the coordinator counts each failure toward the homeserver's `serverUnreachable` (ES 1.3.7), which the lease shows as `offline` until the coordinator's next HTTP answer; the lease ends the engine's own `offline` at any sign of an answer, a 503 included (CR-W13-169). |
| `serverUnavailable`, `rateLimited`, 404 or 405 without a Matrix body (a proxy misconfiguration) | Retry under `RetryProfile.userVisible`; health `serverTrouble` after 3 attempts in a row, attached only to those backoffs, the streak ended by an indexed answer; never terminal, never `offline`: the homeserver answered (C52, server report mode 5; ES 1.3.7; CR-W13-169). |
| `outcomeUnknown` | Never for `/sync`, a read, whose lost answer is `connectivity(.lostAfterSend)`; backed off under `RetryProfile.userVisible` with no health. |
| `protocolViolation` (2xx, document not parseable) | Retry with backoff; after 5 identical failures `SyncHealth.unreadableResponses`, keep retrying at the cap (backbone 2.7). |
| `rejected` with `M_UNKNOWN_POS`, or `M_INVALID_PARAM`/`M_UNKNOWN` on a request that carried `since`, three times in a row with backoff | Continuity loss (6.8). `M_UNKNOWN` here is the classifier's `.unknown`, which since CR-W3-12 is a 400 or another 4xx without a narrower meaning: a `404 M_UNKNOWN` on `/sync` is `.notFound` and retried as server trouble like any other rejection (CR-W13-169), never counted toward continuity loss. |
| `rejected(M_RESOURCE_LIMIT_EXCEEDED)` | `blocked(.resourceLimit)`, `SyncHealth.resourceLimited(ResourceLimit)` with the server's message and `admin_contact`; retry under `maintenance` profile. The account's `ResourceLimitWatch` (fed by `AccountSender` from every request of the account, `/sync` included) makes it the `resourceLimited(limit, retry: .syncRetrying)` health fact (PN 1.10.1) until a later state-changing request (its endpoint's `EffectClass` is a write, never a `GET` or a query `POST` such as `/keys/query`) or a request of a refused kind (the next `/sync` the server answers) succeeds; a refused send or upload makes it `retry: .awaitingUser` (CR-W6-16). |
| `authentication`, `interactiveAuthRequired` | `blocked(.credentials)`; EI's credential recovery decides (backbone 5.1). |

### 6.4 Pipeline

```swift
/// One room's part of a normalised batch; built once, consumed by the writer.
package struct RoomDelta: Sendable {
    /// The room.
    package let room: RoomId
    /// The membership section that won for this room (section precedence below), with stripped state for
    /// invites and knocks.
    package let section: MembershipSection
    /// State update with its semantics decided per room (D3).
    package let state: RoomStateUpdate
    /// Timeline batch in server order, de-duplicated by event ID.
    package let timeline: TimelineBatch
    /// Receipts, coalesced to the latest per (user, type, thread).
    package let receipts: [Decoded<ReceiptEntry>]
    /// Room account data by type.
    package let accountData: [Decoded<AccountDataEvent>]
    /// Server hints kept as hints (Law 17).
    package let hints: ServerRoomHints
}

/// Which section of the sync response a room's data came from.
package enum MembershipSection: Sendable {
    /// `rooms.join`.
    case join
    /// `rooms.invite` with its stripped state.
    case invite(StrippedRoomState)
    /// `rooms.knock` with its stripped state.
    case knock(StrippedRoomState)
    /// `rooms.leave`.
    case leave
}

/// How a room's state section must be applied (sync.yaml `use_state_after`).
package enum RoomStateUpdate: Sendable {
    /// `state_after` present: replaces the listed keys; timeline state events do not touch state.
    case after(StateBlock, scope: SnapshotScope)
    /// Legacy `state`: state at the start of the timeline, then timeline state events applied in order.
    case beforeThenTimeline(StateBlock, scope: SnapshotScope)
}

/// Whether a state block is a complete snapshot or a delta.
package enum SnapshotScope: Sendable, Equatable {
    /// Initial sync or `full_state`: complete for the filtered types (complete minus lazy members).
    case complete(types: StateTypeSelection)
    /// Incremental: only changed keys; absence says nothing.
    case delta
}

/// The `limited` field of a timeline batch as the server sent it.
package enum LimitedFlag: Sendable, Equatable {
    /// `limited: true`.
    case limited
    /// `limited: false`.
    case notLimited
    /// The field was absent.
    case absent
}

/// A timeline batch with what is known about its continuity.
package struct TimelineBatch: Sendable {
    /// Events oldest first, each decoded per item.
    package let events: [Decoded<TimelineEvent>]
    /// `limited` as sent (a hint, never proof).
    package let limited: LimitedFlag
    /// `prev_batch`, present iff sent.
    package let prevBatch: PaginationToken?
    /// The timeline limit this batch was requested with.
    package let requestedLimit: Int
}
```

`TimelineBatch.limited` is consumed in exactly one place (7.3), where it is
converted into `ContinuityEvidence`.

Normalisation rules (pure, `@concurrent`):

| Rule | Detail |
|------|--------|
| Container room ID | Every event found inside a room section (timeline, state, `state_after`, ephemeral, bundled `unsigned.m.relations`, thread summaries) gets that section's room ID; an event whose own `room_id` differs is `malformed` (relations report mode 10). |
| Section precedence | A room present in several membership sections of one response resolves to the non-`leave` section when `leave` is combined with `join`, `invite` or `knock` (a server only emits an active section for the current membership); `join` wins over `invite` and `knock`. The leave section's timeline is still ingested (its events are real), before the winning section's. (Server report mode 3, synapse#14683.) |
| De-duplication | Events duplicated within one timeline, or appearing in both a state block and the timeline, are collapsed by event ID, keeping the first occurrence's position (server report mode 9). |
| Item isolation | Each element is `Decoded<T>`; a malformed element is kept inert with its raw bytes and never shifts others (backbone 8.2). The malformed timeline events of a unit's applied rooms (kept inert, or dropped when no identity reads) are counted by reason (`MalformedTimelineItems`), and once the unit's transaction committed the engine (or the bootstrap job) writes one `error` line with the counts, the reason names and the request's `TraceID` (backbone 7.4), never a line per event (backbone 7.1; PN-S15). The line is never written inside the transaction body: an attempt that rolls back and is applied again would log twice, and would report events that were never stored. |
| Receipts | `m.receipt` content is decoded per (event, type, user) entry; malformed entries are skipped and counted. |
| Ephemeral | `m.typing` goes to the `EphemeralState` map; it is never written. |
| Size | An event whose raw size exceeds 1 MB (the spec limit is 65,536 bytes for PDUs) is stored with its raw bytes truncated to a placeholder and `decode = malformed` (C28 row cap). |

Commit order per segment (refines backbone 2.2):

| # | Step | DC detail |
|---|------|-----------|
| 1 | Fence check; stored position equals `since` (every segment) | |
| 2-3 | Head segment(s) only: `CryptoIngest.applyToDevice` (at most 100 to-device events per head segment, `SegmentBudget.standard`, backbone 2.1), `applyKeyMetadata` (EI) | Re-delivery after an interrupted response is filtered by `olm_seen`. |
| 4 | Head segment only: global account data, push rules first | Decoded per type: `m.push_rules`, `m.direct` (to `direct_entry`), `m.ignored_user_list` (to `ignored_user`), `m.invite_permission_config`, `m.recent_emoji`, image-pack rooms, unknown types raw. |
| 5 | Room segments: rooms, each in `txn.isolated(.room(id))`; a room's final part is never split across segments | (a) own membership transition (9.1); (b) state per 6.6; (c) timeline merge per 7.3, with redactions applied after the events of the same batch and pending redactions applied to targets arriving later; (d) receipts (11.1); (e) room account data; (f) hints; (g) `CryptoIngest.applyMembershipChanges` and `decryptRoomEvents` (EI) with prepared results, re-looking-up any session the snapshot did not find, then, for a stream response, every event this merge placed in main that is an in-room verification event (an `m.room.message` of `msgtype` `m.key.verification.request` or an `m.key.verification.*` event, plaintext or decrypted, an encrypted one with its envelope's cleartext `m.relates_to`) handed in timeline order to `VerificationService.receiveInRoom` (`InRoomVerificationIngest`, EI 1.24); (h) the room's perEvent and perRoom projections (4.1) |
| 5a | State parts of an oversized room (backbone 2.1), each its own transaction before the segment holding the room's final part | A room whose delta exceeds `SegmentBudget` is split by the normaliser: state parts of at most 500 state events or 512 KiB of their event bytes, whichever comes first (and other users' receipts in groups of 500; `SegmentBudget.standard`, backbone 2.1), streamed from the room's indexed state array. The normaliser yields the room's non-member state events (they are few, and include `m.room.create` and `m.room.encryption`) in the first state part, before any member event, so each part's `applyMembershipChanges` decides tracking with the room's real encryption state and a large unencrypted room tracks nobody (EI 1.14); pass 2 reads the room's indexed state array once to collect the non-member events, then yields the member parts. The own member event, the timeline, own receipts, redactions, room account data and the remaining state form the final part. The first state part sets `state_coverage = stale(applyingParts)` and `member_coverage = partial(.partialData)` for the room; the final part sets the values the delta proves (6.7). The room's member coverage from before the first part is kept in `room_parts_coverage` (3.2): the first part inserts it unless a row exists (so a response requested again after a kill between parts keeps the original, not the first part's `partial`), the room's final part, or a whole-room application of the same room, deletes it and restores that coverage when the delta is delta-scoped and leaves the own membership unchanged (a complete list comes back `partial(.partialData)` when the delta shows it stale, 6.10, as the whole delta would leave it), and every `sync_position` write (advance and continuity-loss reset) empties the table. It is durable pending state of the stored position, never of a response (backbone 2.2 rule 4). Each part runs step 5(g)'s `CryptoIngest.applyMembershipChanges` over its own member events only (EI 1.14, idempotent per user), so the final part never tracks the whole member list and a 40,000-member encrypted join writes its tracked users and query intents 500 at a time (attack R3-PERFORMANCE-06). Upserts by key make a re-applied part harmless. People-index rows of members are `SearchIndex` marks, not inline work; `member_display` collisions are recomputed per part for the changed names only. Each part is bounded by those counts, never by a time: the production values are pinned (`ProductionBoundsTests/segmentBoundsAreBackboneTwoPointOnesValues`), a large room is cut at them (`SegmentCursorTests/standardSegmentLimitsSplitLargeRoomIntoPartsOfAtMost500Events`), and a part's bookkeeping and projection work grow linearly with the parts (`SegmentBookkeepingWorkTests/partsOfOneRoomCostBookkeepingLinearInTheParts`, `SummarySegmentWorkTests/partsOfOneRoomCostWorkLinearInTheParts`); 50 ms and 8 MB per part are reported targets (17). |
| 6 | Cross-room projections of this segment's rooms | The ledger (PN) sees each room's whole reduced delta (Law 7). Catch-up candidates stay pending until the final segment, which takes the decisions that need the whole response (catch-up ranking, cap, sound) over the durable pending candidates (backbone 2.2, PN 1.7.4); the episode budget lives in PN's `notify_episode` keyed by the request's `SyncPositionDigest` (the digest of its `since`, or for a skeleton of the continuity epoch it starts, backbone 2.3; PN 1.7.5), so a re-request from the same position after a yield or kill continues it. `CommitOrigin.syncBatch` carries that digest and whether the segment is final (21.1). |
| 7 | Final segment: new position (and `initialized` for a new store's skeleton, section 22, row 22.5); every segment: `commit_seq + 1`, `COMMIT` | |

### 6.5 Bootstrap of a new stream

A stream starts when `sync_position.stream_phase = awaitingSkeleton`: at the
first login of a store, and after a continuity loss (6.8).

```
App (owner)                                     Server
 │ /sync (no since, filter=skeleton, use_state_after)   ─▶
 │ ◀─ next_batch T0, to-device, device lists, account data, every room: summary types of state,
 │    1 latest event, heroes and counts, invite/knock stripped state
 │ write(.syncBatch) per segment (6.4): whole rooms with their summaries, in activity-rank order, seeded with
 │    state_coverage = summaryTypes, bootstrap_plan rows (priority = activity rank);
 │    final segment: position = T0, phase = streaming, lifecycle -> initialized (section 22, row 22.5)
 │ ── live stream continues from T0 in parallel ─────────────────────────────────────────────
 │ bootstrap job (appOnly): one chunk of every pending room, in priority order:
 │    /sync (no since, filter=snapshot(rooms) for up to 25 rooms, else everyRoomSnapshot)  ─▶   (acknowledges nothing, D1)
 │ ◀─ full state (lazy members), 20 latest events, receipts, room account data
 │ write(.job(bootstrap)) per segment and state part (same applier and SegmentBudget as sync, 6.4): per room,
 │    snapshot apply with the stream-wins rule, timeline merge by overlap only, state_coverage = full,
 │    bootstrap_plan.state = done in the room's final part; rooms applied in plan order, rooms the chunk does not hold
 │    skipped (RoomOrdering.chosen)
 │ ... until no pending rows (one chunk unless an interruption left rooms pending)
```

Rules:

| Rule | Mechanism | Failure mode |
|------|-----------|--------------|
| Presence like the stream | A chunk sends the `set_presence` of the role's stream request (6.3 step 2), read from `presence_outbox` in the chunk's own snapshot: in the app, the user's choice (`online` until they choose). tuwunel sets the requesting device's presence from every `/sync` (F-PN9), so a chunk sending anything else would overwrite the choice until the next poll (CR-W6-12). | presence flaps to offline during bootstrap |
| Only `since` acknowledges | Chunk requests carry no `since`; their `next_batch` is discarded; their to-device, device-list and global account-data sections are ignored (D1). The live stream alone advances the position. | C19, C55 |
| Stream wins per key | A chunk records the store `commit_seq` when its request was issued (`issuedAt`). At apply, a state key whose `room_state.written_commit > issuedAt` and `source = streamDelta` keeps its value: the stream's value is at least as new, and any later change reaches the stream anyway. Other keys take the snapshot value; non-member keys absent from a complete snapshot are deleted (they no longer exist at the snapshot's time and the stream has not written them since). | C85, C49 |
| Timeline by overlap only | Chunk timeline events are merged only if they overlap events already in the room's main sequence (7.3 closure by overlap); otherwise they are dropped: events after T0 arrive through the stream and events before the skeleton's latest event are reachable by pagination from the gap the skeleton recorded. | C21, C45 |
| Resumable and bounded | A chunk's response is applied with the sync applier's segments and state parts (6.4, backbone 2.1), each a transaction under the job budget, with a room's plan row set `done` in its final part; a body above 4 MiB spills to `staging/spill/bootstrap.json` (one chunk in flight; backbone 2.1), deleted after the chunk's last part. A kill, an ownership change (acquisition empties `staging/spill/`) or a missing file re-runs the chunk from `pending` (`inFlight` rows reset to `pending` on job start; re-applied parts are upserts), so the chunk never reads another response's bytes (attack R3-PERFORMANCE-07). The response's size is bounded where it is applied, not by the request: a room of 5,000 members (tuwunel sends every member of an encrypted room, D6) is applied in state parts, never one transaction (attack R2-PERFORMANCE-01). | C82, STARTUP-01 |
| One request, not pages | The chunk is every pending room. A room-filtered initial sync costs Synapse the whole account whatever rooms it names: its classic `/sync` builds every joined room's timeline and state and only then drops the rooms the filter does not list (Synapse 1.165 `handlers/sync.py`; its access log showed about 2,177 database transactions per 25-room page of a 500-room account, whichever rooms the page named), so pages cost a whole-account sync each and grew with the square of the account. On a server where pages are cheap, one answer costs the app the same to apply, so the request is the same on every server. Measured on a 500-room account with 50 encrypted rooms of 150 members: Synapse's database transactions for the snapshots fell from about 43,500 to 2,600 and its processor time for the first sync from 42 s to 8 s (`SynapseFirstSyncReportTests`). | quadratic first sync on Synapse |
| An unanswered chunk is asked again unchanged | A chunk the server did not answer in time (the client's first-byte deadline, a connection lost after the request left, a gateway's 504) or that failed for a reason outside it is asked again after the maintenance backoff with the same rooms, filter and `set_presence`, so a server that finished the first computation late can answer from its cache (Synapse keeps a finished `/sync` answer for `sync_response_cache_duration`, two minutes by default); only the client's deadline grows. After four unanswered tries in a row (about half an hour) the job reports `SnapshotStanding.serverSlow`, which the room list's footer words as "<server> is slow to send room details · Fabric will try again later", and stops until the next lease or skeleton; the next applied chunk reports `fetching`. | a slow server never answers in time and the job loops |
| Notifies exactly what the stream would have | Chunks merge timeline events by overlap only, so a chunk places only events newer than the skeleton's latest event, which are after the room's notification horizon (PN 1.7.3). An event that reached the server after `T0` and that a chunk places before the long poll delivers it is evaluated in the chunk's transaction, by age; the stream's later delivery finds it placed and evaluates nothing. Either order yields exactly one candidate (attack R1-IC-01). | notify-once |
| Readable before `initialized` | Readers may read an `awaitingFirstSync` store (the lifecycle restricts ownership, not reading, backbone 2.6). Skeleton segments commit whole rooms with their summaries, ordered by activity rank (below), so ES's room list renders each committed segment, most active first, with a "Loading rooms" state until the store is `initialized` (ES 1.4.3). The first segment commits only after the server has computed the whole skeleton and Fabric has downloaded and indexed it (the reader is two-pass, 6.4), so this shortens only the apply phase; time to the first rooms is bounded by server compute plus transfer, which ES-B18 measures and reports to the owner (backbone 9.1, attack R3-PERFORMANCE-05). Notifications are unaffected: a new store's skeleton is at or behind every room's horizon (PN 1.7.3). | attack R2-PERFORMANCE-09 |
| Left rooms only when held | Both skeletons (`.initialLogin`, `.afterContinuityLoss`) set `room.include_leave` (`definitions/sync_filter.yaml`), so the server lists the rooms the user left; the applier keeps a left room the store has never seen only when its own member event removed or banned the user over a `join` its `unsigned.prev_content` states, which becomes a held room (10.5, `HeldRooms.keepsUnseenLeave`); every other unseen left room is skipped whole (no `room_meta`, no events), so a new store holds no room the user left or never joined. A room the store knows is applied as always. The live filter does not set the flag: an incremental response carries every leave of its window. On a server whose `m.forget_forced_upon_leave` is enabled, a forgotten room is never listed, so held rooms there come only from the store (CR-W3-14). | a removed user's new device shows nothing; left rooms flood a new store |
| Agent continues without it | The store is `initialized` after the skeleton's final segment commits; the agent can own and stream; rooms at `summaryTypes` coverage are complete for everything the agent needs (summary state types, own membership, push context: power levels, member counts from hints, own member event). Bootstrap resumes on the app's next ownership. | REQUIREMENTS notifications |
| Encrypted sends wait for coverage | `RoomFactsSource.memberCompleteness` is `partial(.notYetLoaded)` until the room's membership is complete (9.3); a send triggers the member fetch rather than waiting for the job. | C17, C35 |

Activity order at bootstrap: the skeleton gives no server order between
rooms; rooms are ranked by their latest event's `origin_server_ts` clamped to
the response's receive time, then room ID. This seeds `bump_commit` (all equal,
the skeleton commit) and `bump_ts`; from then on order follows commit order
(10.4). A forged future timestamp therefore cannot place a room above rooms
active after login.

### 6.6 Room state model

```
apply(RoomStateUpdate, timeline, txn):
  switch update:
  case .after(block, scope):
      for each state event e in block (decoded per item; malformed still has type and state_key or is skipped):
          writeKey(type, stateKey, e, source: scope == .complete ? .snapshot : .streamDelta)
      if scope == .complete(types):
          delete non-member keys of `types` not in block (subject to the stream-wins rule for chunk snapshots);
          for a room applied in state parts (6.4) this runs in the final part only and deletes the non-member keys
          of `types` whose written_commit precedes the room's first part, so no key set is held in memory
      timeline state events: stored as events only
  case .beforeThenTimeline(block, scope):
      apply block as above
      for each timeline state event e in order: writeKey(..., source: .legacyReplay)

writeKey(type, key, e, source):
  validity = RoomVersionRules.validateStateContent(type, e.content) ? .valid : .invalidTreatedAbsent
  upsert room_state; if type == m.room.member: upsert room_member (decoded index)
  if type == m.room.encryption: EncryptionState.observe(e, validity)            // 9.4, monotonic
  if type == m.room.create: room version, predecessor, creators (v12)
```

| Rule | Detail | Failure mode |
|------|--------|--------------|
| Only snapshots replace | Timeline events never change state when `state_after` is present; legacy replay happens only when the server omitted `state_after` for that room (D3). | C85, sync report mode 6 |
| Invalid content is "absent" | A state event that fails its type's validation updates the key with `validity = invalidTreatedAbsent`; readers treat the key as absent (backbone 8.2), so the map never diverges from the server's keys. `m.room.server_acl` has no checked members, because the schema gives every member a default (a non-boolean `allow_ip_literals` is true; a missing or mistyped `allow` or `deny` is an empty list, and a list keeps its string entries): a mistyped ACL therefore reads as an ACL, never as absent, and only content that is not an object is invalid (CR-W12-96). | C47 |
| Deltas never delete | Absence from a delta says nothing; deletion only by a complete snapshot (initial sync, `full_state`, `GET /state`). | C49 |
| Security state is monotonic | `room_encryption` never leaves `encrypted` (9.4). | C62, C86, C90 |
| Power levels by room version | `RoomVersionRules.powerLevels` accepts string integers in v1-v9, integers only from v10, and treats creators as above every integer from v12 (MSC4289); capabilities are a pure function of (room version, create event, power levels, own membership, encryption) (9.7). | rooms report M9 |

### 6.7 Coverage

| Value | Becomes `complete`/`full` when | Becomes `partial`/`stale` when |
|-------|--------------------------------|--------------------------------|
| `state_coverage` | A complete snapshot for all types lands: bootstrap chunk, repair, the state refresh that follows a join or a lagging `state_after` (9.1, 6.10), or a join's own state block when it carries `m.room.create` (D24); all except the last use `GET /state` or a room-filtered initial sync. A snapshot fetched before the commit of a `stale(laggingStateAfter)` changes neither coverage: the refresh fetches again. | Membership epoch change (rejoin after leave: `stale(epochChanged)` until the join's state is complete), continuity loss (`stale(continuityLost)`), repair start, the first state part of an oversized room (`stale(applyingParts)` until its final part), a stream delta of a joined room whose `state_after` lacks a later event its own timeline carries for a key that decides who gets the room's keys (`stale(laggingStateAfter)`, kept by the refresh's chunks until it finishes, 6.10). |
| `member_coverage` | A complete member list for the room is committed: `GET /members?at=<position>` (D12), `GET /state`, a join's state block that carries `m.room.create` (D24; incremental requests never lazy-load, so its member events are complete), or a snapshot without lazy loading (tuwunel encrypted rooms, D6, are recognised only through the response actually containing all members, which Fabric cannot verify, so it does not count). Once complete, incremental deltas keep it complete across limited timelines, because incremental requests never lazy-load members (6.2). A room that stays partial gets its senders resolved on demand (9.3). | A membership epoch change, continuity loss, a delta answered with lazy-loaded members (only skeleton and bootstrap responses are requested so), the first state part of an oversized room (until its final part), or the `memberCountMismatch` anomaly (6.9). A non-contiguous batch alone no longer makes it partial (attack R1-P10). |

The member fetch uses `at` = the stored position token when the request is
issued; the apply checks that `room_meta.live_gap_seq` and `room_epoch` are
unchanged since then (no non-contiguous batch, no reset) and that
`member_coverage_commit` is not after the commit the fetch was planned at (no
other read completed the list, no delta showed it stale: a member event a
lagging `state_after` lacks marks the list partial again at its own commit,
even a partial list, 6.10; no delta began or finished its state parts: the
first part marks the list partial and the final part writes the coverage it
restores at its own commit, 6.4 step 5a), otherwise `discardedStale` and a
refetch. The answer of a fetch planned before such a delta is taken at the
position before it, where the member who joined is missing. No whole member
read is planned while a stream delta of the room is being applied in state
parts (`room_parts_coverage` holds the room): the position is still the one
before the delta, so the answer would be older than the member keys the
earlier parts wrote, which the stream-wins rule keeps only when written after
the plan. A send waits for the final part (`waiting(.completeMembership)`),
`sync.resolveSenders` reads its sender alone and `sync.loadMembers` waits at
`awaitParts` for the commit that ends the parts (the final part's, which also
stores the new position) and plans its read then. A complete snapshot fetched
outside the stream (repair, refresh, bootstrap chunk) completes the member list
only when the list was not marked partial after the snapshot's commit: a
`state_after` that lagged its own timeline for a member marks only the list in a
room confirmed unencrypted (6.10), and the snapshot may be the state that delta
lagged behind.

A limit remains: the position is written only by a response's final unit
(segment or part, 6.4), and the store does not record the commit it was
written at, so a member read planned after a room's delta committed in an
earlier unit of a response that is still being applied (a whole room in an
earlier segment, or after the room's final part) is answered at the position
before that delta, and the stream-wins rule does not keep the delta's member
keys from its plan's point of view. In an encrypted room awaiting the refresh a
lagging `state_after` asked for, the refresh decides the recipients instead.

### 6.8 Continuity

`sync_position.continuity_epoch` and per-room `live_state`/`live_epoch`
express which rooms' live ends are continuous with the stream.

| Event | Effect |
|-------|--------|
| A batch appends to a room's main sequence with a contiguity proof (7.3) | `live_state = continuous`, `live_epoch = continuity_epoch`. |
| A batch for a room is not proven contiguous | Gap recorded, `live_gap_seq + 1`; `live_epoch` set to the current epoch after the append. |
| A batch splices an island that extends past the batch's newest event (7.3) | `live_state = sealed` (the live end is a gap) until a later batch overlaps the island's newest events. |
| A room's delta is quarantined (6.9) | `live_state = sealed` behind the quarantine gap, so the next batch is never `streamContinuous`. |
| Own membership leaves joined | `live_state = sealed`. |
| Continuity loss | Global, below. |

Continuity loss triggers: the server rejects the position (6.3), the live
filter's digest changed (6.2), EI reports a rolled-back or copied store
(`StoreIdentityVerdict.rolledBack`, 15), or a migration declares
`requiresStreamReset`. Procedure, one fenced transaction:

1. `stream_phase = awaitingSkeleton`, `token = NULL`, `continuity_epoch + 1`.
2. Every room: `live_state = sealed`, `member_coverage = partial(.staleAfterContinuityLoss)`,
   `state_coverage = stale(.continuityLost)`, `room_epoch + 1` (in-flight room
   work is discarded, backbone 6.3).
3. `CryptoIngest.continuityLost(in:)` (EI 1.16): every tracked device list dirty.
4. Health notice `streamReset` (logged at `notice`, shown subtly).

Nothing is deleted. The next request is `skeleton(.afterContinuityLoss)`
(6.2, with receipts), whose `SyncPositionDigest` is derived from the new
`continuity_epoch` (backbone 2.3), so its catch-up episode is new even if an
older skeleton's episode was never closed (attack R3-INTEGRITY-07): rooms absent from it are reconciled to `left` after
`GET /joined_rooms` confirms (M3; a guest reads each absent room's own member state instead, 9.10); when that read fails,
each absent room's own membership is checked by `sync.verifyOwnMembership`, asked again at its growing pace until
answered, so a room left on another device is not kept for good; the room list stays visible throughout (R6),
and a room whose skeleton event is new gains a gap at its live end; a room
whose skeleton event is already stored merges by overlap and gains no gap. The
skeleton's new latest events are after the rooms' notification horizons, so
they are evaluated by age, with this response's receipts already applied (PN
1.7.3, attack R1-B3), and every new live-end gap gets PN's notification gap fill
in rooms that can notify. The agent can therefore process a continuity loss
on its own. After a continuity loss the bootstrap job runs again for all
joined rooms in the app (their coverage is `stale`).

### 6.9 Fault isolation, anomalies and per-room repair

Isolation units are backbone 2.7's. DC adds the quarantine write, anomaly
detection and the repair procedure.

Quarantine (attacks R1-B14, R2-INTEGRITY-02, R3-INTEGRITY-01, R3-INTEGRITY-03).
When a room's savepoint rolls back during a sync segment, the room's delta is
split into what the server sends again and what it never does. The timeline is
treated as not delivered at all, using the same live-end gap write as a
limited batch with zero events (7.3); the residue that the server never resends
is applied at once in a savepoint of its own:

| Write | Detail |
|-------|--------|
| First membership | Only for a room with no `room_meta` row: before the residue, the own membership its `join` or `leave` section states goes through the own-membership machine with `sectionOnly` evidence and `OwnMembershipWriter` (9.1), exactly as a synced delta without an own member event sets it (invite and knock sections take the residue's stripped-state path). The room's encryption stays `unknown`, so a send reads the state endpoint before anything goes out (12.4, C86). A room already known keeps its stored membership: a failed delta proves only its section, and turning a stored `left` beside a sticky `unencrypted` into `joined` could release plaintext. Without this row the gap write created the row with the unseen default `left`, so a send into a DM whose first delta was quarantined failed as `notJoined` and, since the repair's snapshot never decides membership, the room stayed `left` until its next delta (C20, `faultInOneRoomQuarantinesItAndBlocksPlaintextUntilRepair`). |
| Residue | In a second `txn.isolated(.room(id))` after the rollback, apply the delta's own receipts (11.1), room account data (including `m.fully_read`) and invite or knock stripped state through their normal paths. A receipt that names an event not yet placed is stored with that event and resolves when the gap fill places it (11.1), so the events read on another device are already known to be read when they are placed. Only if this savepoint throws too is the latest value per key upserted into `quarantine_item` (`ownReceipt:<type>:<thread>`, `accountData:<type>`, `stripped`). Other users' receipts, typing and state are not kept: presentation refreshes the first from later traffic, and repair takes state from `GET /state`. |
| Seal and gap | `live_state = sealed`, `live_gap_seq + 1`, and a gap at `main`'s live end with `cause = quarantined`, `backward_token` = the response's `next_batch` (a valid `from` for `dir=b`, D19) and `forward_token` = the request's `since` when the live end was continuous. Never the batch's `prev_batch`: it points before the batch's timeline, which is right for a limited batch whose events are placed after the gap and wrong here, where nothing was placed, because a fill from it would skip the quarantined events. With `next_batch` the gap covers every event of the delta whether its fill runs before or after the next batch for the room. Beside a gap already at the live end it coalesces into that gap's row (7.3). Marks `timeline` at the room, so PN's ledger records the gap after the horizon and creates its notification gap fill in this transaction (PN 1.7.4 step 11). |
| `quarantine` | Upsert the room's row: `deltas + 1`, `last_commit`; `first_raw` and `failure` only for the first delta since the last repair. |
| Health and repair | `room_health = degraded(quarantined)`; enqueue `sync.repairRoom` (idempotency key `repair:<room>`, unique among live intents, backbone 4.2); PN's `quarantinedActivity` alert. |

Why this is enough: the next batch for the room cannot be `streamContinuous`
(the live end is sealed), so it is appended after the gap and never shown as
contiguous with the events before it; the quarantined events stay on the
server and are placed by the gap's normal fill (the ledger's notification gap
fill, a visible-gap page, the unread prefetch) at their true position in
server order, with the residue's receipts already stored and resolved in the
placing transaction, so events read on another device are suppressed and
unread ones become candidates exactly once by first placement (PN 1.7.3). If
the fault is deterministic for those events, the fill's merge fails in its
room savepoint, the gap becomes `unavailable` and stays visible as a gap
(7.4), with the alert and `degraded` health; nothing is ever shown in the
wrong order. A room that faults on every batch keeps one `quarantine` row (and
`quarantine_item` rows only when its residue faults too); consecutive
quarantine gaps coalesce into one, whose tokens span from the first delta's
`since` to the latest response's end.

| Anomaly (`RoomAnomaly`) | Detected by | When |
|-------------------------|-------------|------|
| `quarantined` | room savepoint rollback (backbone 2.7) | ingest |
| `missingCreate` | RoomSummary: joined room with full coverage and no `m.room.create` row | perRoom stage |
| `ownMembershipMismatch` | membership machine: joined section but own member row says leave, or vice versa, with no own member event in the batch | ingest |
| `memberCountMismatch` | RoomSummary: member coverage complete and `server_hint.joined_count` differs from local joined count for 3 consecutive batches that touched the room | perRoom stage |
| `encryptionDowngrade` | `room_encryption.downgrade` set | ingest |
| `projectionMismatch` | production audit (4.1) | job |
| `userRequested` | "Repair room" command | command import |

Repair is the intent kind `sync.repairRoom` (lane `.serial(.room(id))` is not
used, so a stuck send never blocks repair; the kind uses `.independent` with
idempotency key `repair:<room>`, which a failed repair does not hold, backbone
4.2). Repair replaces state and recomputes projections; it never touches the
timeline. Its former `fetchLatest` step is removed (attack R3-INTEGRITY-02): a
`/messages` page fetched before several interleaved sync commits is stale by
construction and cannot be spliced at the live end, and since a quarantined
delta's gap now spans the whole delta (above), the gap's fill already brings
back every quarantined event in server order, so no repair step needs the
latest events.

| Step | Placement | Action |
|------|-----------|--------|
| `capture` | local | Record `room_epoch`, mark `room_health.state = repairing`. |
| `fetchState` | remote, `readBack` n/a, idempotent read | `GET /rooms/{roomId}/state`, the body spilled to `staging/spill/intent-<intent id>.json` when large (one fixed name per intent, overwritten by a retry, backbone 2.1); the issuing commit is kept in the payload for the stream-wins rule. |
| `applyState` (repeated) | local, chunks | Check `room_epoch` unchanged (else `discardedStale` and restart at `capture`). If the spill file is missing (always after an ownership change, whose acquisition empties `staging/spill/`, backbone 2.1), the step returns the typed outcome `snapshotMissing`: `.next(.fetchState)` with the cursor cleared, so the snapshot is fetched again and nothing reads a file another process wrote (attacks R3-INTEGRITY-06, R3-PERFORMANCE-03). Otherwise upsert at most 2,000 state keys or 2 MiB per transaction from the snapshot with the stream-wins rule (`SnapshotChunkLimits`: counts only, read 25 events at a time, so a snapshot's chunk boundaries are the same in every run, CR-W13-37), a cursor and the commit of this snapshot's first chunk in the payload; people-index rows become `SearchIndex` marks, not inline work; the last chunk deletes the non-member keys that are absent from the snapshot (those written before this snapshot's first chunk and not protected by the stream-wins rule, so keys an abandoned earlier snapshot wrote are judged against the new one), sets member coverage complete and state coverage full, and the spill file is deleted after that commit. A 20,000-member room is ten transactions, never one; their bounded work keeps each within 17's 50 ms target, which the bench reports and no gating test asserts (attack R1-P6). |
| `replay` | local | Replay the room's `quarantine_item` rows, if any, through the normal paths (own receipts by the rule of 11.1, room account data, stripped state). Quarantined timeline events are not re-ingested from raw bytes: they come back through the quarantine gap's fill in server order (above). |
| `rebuild` (repeated) | local, chunks | `projection.rebuild(.room(id))` for every DC projection and PN's ledger derived layer, chunked by key count with the epoch check; delete the `room_health` row. A projection whose whole-room rebuild grows with the room conforms to FabricSync's `ChunkedRoomRebuild` (`rebuildChunk(of:from:within:in:)` from a `RoomRebuildPosition`, `.start` or `.resume(cursor)`, returning `.more(cursor)` or `.finished`), which the step runs one chunk per transaction, each chunk stopping at the first batch boundary at which it has walked 2,000 keys (`RoomRebuildBudget.standard`; a count, never a time, so a room's chunk boundaries are the same on every machine and in every run, CR-W13-37), with `room_epoch` checked before each chunk and `{projection, position}` (`["start"]` or `["resume", cursor]`) kept in the payload, so a crash, kill or handover resumes at the next chunk; a cursor that does not decode restarts that projection at `.start`; any other projection rebuilds the room in one `rebuild(.room(id))` transaction. The conforming projections are `RoomSummary` (member names in batches of 250 members, then the row) and `RelationsIndex` (the first chunk deletes the room's stray relation rows, whose relating event is not stored in the room, before anything reads a relation row; then relation rows and assignments, then effective content, in batches of 200 events in `(type, event_nid)` order through `event_room_type`, with no rows for an event that is no input (8.1); then aggregates and thread summaries from the rewritten relation rows). The stray delete and the tail are bounded by the room's own relation rows, stored aggregates and thread summaries (`event_relation_room`, `reaction_aggregate_room`, `thread_summary_room`) plus the account's unreconciled outgoing items, never by the room's events or other rooms' rows. |
| `verify` | local | Re-run detectors; when none fires, delete the room's `quarantine` and `quarantine_item` rows (their values were replayed by `replay`). When one fires (or the room was quarantined again after the capture), the room is degraded with this repair counted: a repair counts as consecutive only when it ends with the room's recorded anomaly (`RepairCapture.prior`, `{anomaly, count}` read at `capture`, absent for a healthy room), and a changed anomaly restarts the count at 1. An intent runs at most two passes (payload `pass`: `first`, `again`): when the first ends degraded and the count is still below two, the same intent starts again at `capture`, because a quarantine reported while it ran queued nothing (it holds `repair:<room>`) and only this continuation replays the new `quarantine_item` rows; the second pass ends the intent whatever it finds, and the room stays degraded until that anomaly is reported again. A second consecutive repair with the same anomaly keeps `degraded` visible and stops automatic repair for that room (no repair loop), offering the manual action; its quarantine rows stay (bounded by keys) until a repair verifies; PN's `quarantinedActivity` alert carries a generation: after the user dismisses it, a later quarantine of that room presents a new generation once the homeserver clock is an hour past the previous one's `shown_at` (immediately after a withdrawal), so the room is never silently mute (PN 1.7.3). A room quarantined again after a successful repair starts a new quarantine row and enqueues a new repair. |

Repair never deletes events, receipts, outgoing rows or crypto state; it
replaces derived server state from an authoritative snapshot and recomputes
projections (C23). Its network read is idempotent, its chunks are upserts
guarded by the epoch check, and its only scratch file is refetched when
missing, so a crash, kill or handover at any step, between any two chunks,
resumes safely. A repair that ends `failed` stays visible with the room's
`degraded` health and never blocks the next repair of the room (backbone 4.2).

### 6.10 Spec, not Synapse

| Behaviour Fabric must survive (tuwunel and the spec-minimum proxy profile exercise it) | Handling |
|--------------------------------------------------------------------------------------------|----------|
| Lazy loading on incremental syncs, own member event absent, leave echoes never sent (rooms M14) | Member coverage tracking (6.7); own membership machine (9.1); fetch own member via `GET /state/m.room.member/{self}` when needed. A complete member list whose joined or invited members fall short of the `m.joined_member_count` or `m.invited_member_count` the same batch reports becomes `partial(partialData)`, so an encrypted send fetches the members first instead of leaving a member out; the server sends a count only when it changed, so a list a fetch completed is not marked again until the next change (W13.1's `lazy-everywhere` sweep, BB CR-W13-3). |
| `end` omitted at room start in `/messages` (C46) | Pagination termination rules (7.4): a backward page without `end` ends at `roomStart` when nothing older is stored. A server-quirk case over every `ServerFace` (`backPaginationToTheRoomsCreationEndsAtItsStartWithNoGapAndAsksNothingMore`, the seeded pagination history) pages a room back to its creation: the room-start boundary, no gap, tuwunel's order, and no further `/messages` request. |
| `device_one_time_keys_count` omitted when zero | EI (`Knowledge<...>`). |
| Empty arrays omitted, `null` for optional lists | Response models follow OpenAPI optionality; absent collections decode empty only where the spec gives no other meaning (backbone 8.2). |
| `state_after` falls back per room to `state` (D3) | `RoomStateUpdate` per room. |
| `state_after` lags its own timeline: tuwunel releases an event's stream position and wakes long polls when it appends the event, and moves the room's current state to it only afterwards, so a sync answered in between carries the event in its timeline and a `state_after` from the state before it. The same shape comes from state resolution keeping a timeline event out of the room's state, and a client cannot tell the two apart | The rule: `state_after` stays the room's state, and the room is refreshed before its next encryption; the timeline's later event never wins. The spec lets a client update its state only from `state_after` when the field is present, never from the timeline (`use_state_after`, v1.16), and the timeline's event may be one state resolution left out (a rejoin that lost to a ban), so taking it could share keys with someone the room excludes, while keeping the old view without a refresh encrypts the next message without the key for a member who joined, who never reads it (`GuestVerificationSystemTests`, the guest's first message from B). It applies to the keys that decide who gets the room's keys: another user's `m.room.member` (the recipients) and `m.room.history_visibility` (whether invited members get the keys, the `shared_history` flag of new sessions and the rotation on its change, the history share on invite). `m.room.encryption` already reaches the encryption state from the timeline (9.4, sticky); the own membership is read back (9.1); no other key decides who gets a key (join rules and power levels decide who may join, invite or send, not who receives), so a lag of any other key (power levels, name, topic, canonical alias, join rules, a tombstone, a custom type; tuwunel tears its answer for these too) queues the same `sync.refreshRoomState` when the stored key does not already hold the timeline's event, and leaves the state coverage as it is, so no send waits for it: nothing later repeats the event, and without the read the room kept its old levels or name for good (`StateSections.otherStateOutsideBlock`; `RoomSettingsPowerCapabilityTests.aPowerLevelChangeTheServersStateAfterLacksStillTakesTheControlAway`, second test-strength audit B23). When the timeline's last event of such a key is neither the block's event of that key nor the stored one (a key an earlier state part of the room wrote with that event lacks nothing), a joined room gets `state_coverage = stale(laggingStateAfter)` at that commit and `sync.refreshRoomState` (`GET /state`, answered from the room's state when asked, after the delta was served). Until a complete snapshot fetched after that commit lands, `RoomFacts.recipients` and `RoomFacts.historyVisibility` read `unknown(.partialData)`, so EI shares no key and creates no session, a send's `awaitPrerequisites` waits (`waiting(.completeMembership)`) instead of reading the members, which would leave the visibility uncorrected, and a history share on invite waits for the refresh (`RoomFacts.pendingStateRefresh`, EI 1.30) instead of reading the unknown visibility as not shared. A snapshot fetched before that commit changes neither coverage (6.7): an earlier refresh's or repair's next chunk answers `stale` and it fetches again, and a bootstrap chunk leaves the wait to the queued refresh. A delta that commits while the refresh is live finds its key held and queues none; the refresh answers it, since its `discardSpill` step goes back to `capture` when the room still waits after the snapshot's last chunk wrote `full`. A member event among those keys also marks the member list partial at that commit, even a partial one, so a member read planned before it, answered at the position before the join, never completes the list (6.7, `discardedStale`). A member event among them whose membership takes its user out of the room's key recipients (a leave, kick, ban or knock) while the stored key still holds the user joined or invited is a departure (`RoomStateOutcome.laggingDepartures`): the member index keeps the block's membership, but EI hears of it with the delta's member changes, so the room's outbound session is marked `retiring` at that commit as for a departure the block carries (EI 1.19, S5), and a send prepared before the delta fails `sessionReplaced` at `encrypt` and prepares again, waiting for the refresh, instead of encrypting a message the member who left could read. The mark is cleared only by the session's replacement, so no member read answered at the older position, which still lists the member, hands the session back. A block whose members were lazy-loaded (the skeleton's and the bootstrap's) carries only the member events of the timeline's senders (spec `lazy_load_members`), so for it only a sender's member event counts (a join is sent by the joiner); the invite, kick or ban of a user who sent nothing is missing by request, and the lazy list is partial anyway. A server that lazy-loads a delta Fabric asked for whole (the `lazyEverywhere` face) cannot be told from one that lags there, so such an omission still refreshes the room: a request, never a key shared with someone the room's state excludes. A room confirmed unencrypted shares no key: a member event among those keys marks only its member list partial (no `GET /state` of a large public room for each disagreement), which no snapshot fetched before that commit completes (6.7), so the first send after the room turns encrypted reads the members; a lagging history visibility is refreshed there too, since nothing else would correct it before it decides the room's first sessions. Member counts above the list mark only a complete list: the server sends a count with every membership change, so marking a partial list again for each count would refuse every read of a busy room's members. The member checks read the delta whatever the list's coverage: the final part of a delta applied in state parts finds the list partial, which its first part marked, and the coverage kept from before the parts comes back partial, not complete, when either shows the list stale (6.4 step 5a). |
| Invalid `since` answered as a full delta (D9) | Fabric only sends tokens it received; rollback is detected by EI (15). |
| `timeout` clamped by the server (D8) | First-byte deadline derived from the requested timeout plus 15 s for long polls and from the computed-request profile for `timeout=0` and skeletons (6.3), never from the server's behaviour. |
| Same room in `leave` and `invite` | Section precedence (6.4). |
| Events delivered twice | Upserts by event ID; no re-notification (arrival recorded once). |
| `/relations` order differs between servers (relations mode 7) | Responses normalised by `dir` per spec before merge. |
| Bundled aggregations absent unless configured (`bundle_edit_relations` false by default on tuwunel) | Bundles are hints only (8.9). |

Proxy profiles (`FabricTestHarness.ProxyProfile`) are the faces of the
server-quirk cases (`ServerFace`, tagged `.serverQuirks`; ES 1.13.3,
docs/TESTING.md rule 7), which run in the normal suites rather than as
whole-suite sweeps:
`spec-minimum` (strip optional fields, omit empty arrays, omit `end` at room
start, omit zero OTK counts, remove `state_after` support by dropping
`use_state_after` from requests; the entries of maps such as `failures` and a
non-zero OTK count or the unused fallback key types, which the spec requires,
stay, BB CR-W13-3), `lazy-everywhere` (strip member events not
required by spec from every response, including encrypted rooms),
`hostile` (duplicates, cross-section rooms, future timestamps, malformed
items) and `skewed-age` (PN-S17's clock skew). A test is tagged when the Fabric
path under test decodes or reasons over a response a profile changes on purpose:
the rows of this table (sync state completeness, D24, and legacy `state`; lazy
members; duplicate or misplaced rooms and events; optional key counts and
`/messages` `end`), timestamps and age (PN 1.3.4, PN-S17) and the guest version
gate.

---
## 7. Timeline model

### 7.1 Order keys

```swift
/// A position in one persisted order (room sequence or thread sequence). Compared by bytes (FabricCore).
/// Encoding: 8 bytes big-endian of `major` with the sign bit flipped, then `minor` bytes; no trailing zero byte.
package struct OrderKey: Sendable, Hashable, Comparable {
    /// Integer part; appends increment it, prepends decrement it, gaps reserve 2^32 of it.
    package let major: Int64
    /// Fraction for the rare insertion between two adjacent majors.
    package let minor: [UInt8]
    /// The stored BLOB.
    package var bytes: [UInt8] { get }
    /// Decodes a stored BLOB; malformed bytes are `corruptRow`.
    package init(bytes: [UInt8]) throws(OrderKeyError)
    /// Byte order equals (major, minor) order.
    package static func < (lhs: Self, rhs: Self) -> Bool
    /// `count` keys strictly between the bounds, evenly spread, shortest first.
    package static func between(_ lower: KeyBound, _ upper: KeyBound, count: Int) -> [OrderKey]
}

/// One side of an insertion range.
package enum KeyBound: Sendable, Equatable {
    /// No item on this side (start or end of the sequence).
    case open
    /// The neighbouring item's key.
    case key(OrderKey)
}
```

`between` uses the free majors between the bounds when there are enough, and
otherwise fractions under `lower` (base-256 midpoint subdivision). Allocation
rules make fractions rare:

| Operation | Keys |
|-----------|------|
| Contiguous append of n events at the live end | `last.major + 1 ... + n` |
| Gap inserted at the live end, then n events | gap item `last.major + 1`; events from `last.major + 2^32` |
| Back-pagination into a gap between majors g and h | majors counting down from `h - 1` (2^32 slots per gap) |
| Prepend at the top of a sequence | majors below the first item |
| Insertion next to a known event with no free major | fractions (7.3 rule "place next to known neighbour") |

`OrderKeyTests` property-test strict order, count and termination of `between`
for each key of a 90-key boundary catalogue (smallest and largest majors,
adjacent majors, fractions of one to eight bytes) against the next two keys in
key order and against open sides, with every returned fraction at most four
bytes longer than the longer bound's; and the length bound of repeated
insertion at one spot by the exact keys the first and the 100,000th insertion
get, both still three-byte fractions (20.4, CR-W13-58).

### 7.2 Sequences, items, boundaries

A room has one `main` sequence and zero or more `island` sequences (backbone
Law 5: one persisted order, explicit unknown ranges):

| Element | Meaning |
|---------|---------|
| `main` | The order connected to the live stream. Its last item is the live end; `room_meta.live_state` says whether that end is continuous with the stream. |
| `island` | A run of events whose position relative to `main` is unknown (from `/context`, a permalink, a search result, a server search hit). Always bounded by gaps on both sides until merged. Islands merge into `main` (or each other) as soon as a batch proves overlap. |
| event item | One event, at most once in all sequences of the room (`timeline_item_event` unique index, D18). |
| gap item | Unknown events between its neighbours, with the tokens to fetch them (`timeline_gap`). |
| boundary item | `roomStart` (the `m.room.create` event is stored or `/messages` returned no `end` without a `to` bound) or `visibilityLimit` (the server returned no `end` while older stored events exist: history no longer visible to the user). Pagination never passes a boundary. |

```swift
/// One item of a timeline window as presentation sees it; identities are stable across every update.
package enum TimelineItemID: Sendable, Hashable {
    /// A remote event.
    case event(EventId)
    /// A local echo; keeps this identity after the server assigns an event ID (12.6).
    case outgoing(TransactionId)
    /// A gap.
    case gap(GapID)
    /// A boundary at its place: a sequence may hold more than one `visibilityLimit` (7.3), so the order key keeps
    /// two of them two rows.
    case boundary(SequenceID, Boundary, OrderKey)
    /// A synthetic separator, derived deterministically from its neighbours.
    case dateSeparator(DayStamp, after: AnchorID)
}
```

### 7.3 The merge algorithm

Every timeline write (sync append, pagination page, context island, repair,
bootstrap chunk) goes through one function:

```swift
/// Places a server-ordered batch into a room's persisted order (7.3). Pure decision plus writes.
package struct TimelineMerge {
    /// Applies `batch` at `site`, returning what happened, inside the room's transaction.
    package static func apply(_ batch: ServerOrderedBatch, at site: MergeSite, evidence: ContinuityEvidence,
                              in txn: inout WriteTransaction) throws(StoreFailure) -> MergeOutcome
}

/// Where the batch belongs according to the request that produced it.
package enum MergeSite: Sendable, Equatable {
    /// After the main sequence's live end (sync).
    case liveEnd
    /// Inside a gap, from its newer side going back (dir=b) or older side going forward (dir=f).
    case gap(GapID, PaginationDirection)
    /// A new island around a focus event (context, permalink, search).
    case island(focus: EventId)
}

/// What proves that a sync batch continues the live end; `limited` alone never does (C21).
package enum ContinuityEvidence: Sendable, Equatable {
    /// The room's live end is continuous with this stream epoch, the batch is not limited,
    /// and it holds fewer events than the requested limit.
    case streamContinuous
    /// Nothing proves contiguity; only overlap by event ID can join the batch.
    case none
    /// A pagination response: closure if it overlaps, or if `to` was set and `end` is absent.
    case paginationResponse(end: PaginationToken?, bound: PaginationBound)
}

/// Whether a pagination request carried a `to` token.
package enum PaginationBound: Sendable, Equatable {
    /// `to` was set (the gap's other side).
    case toBounded
    /// No `to`.
    case unbounded
}
```

Algorithm for batch B (oldest first) at a site:

1. **Known and unknown.** Split B into events already placed in this room
   (any sequence) and unknown events. Events placed elsewhere never move: a
   stored event keeps its slot for life (scroll anchors and receipt positions
   are stable, receipts never decrease).
2. **Place unknown runs next to known neighbours.** For each maximal run of
   unknown events: if it has a newer known neighbour in B, insert it
   immediately before that neighbour; else if it has an older known
   neighbour, immediately after it; else (B has no known events) at the site.
   For the live end the site is after the last item; for a gap it is the
   gap's newer side (dir=b) or older side (dir=f); for an island a new island
   sequence. Server order inside B is preserved for every inserted event.
   At the live end a repeated event anchors nothing before it: an event that
   was in `main` before the merge, follows an unknown run in B, and already has
   an event or a boundary right before it in `main` leaves no room for the run
   (the stream delivered it earlier, so the server repeats it out of order, as
   the `hostile` profile does). It keeps its slot. When the item right before
   it in `main` is the run's older known neighbour in B, it counts in B as
   standing before the run, so the run goes right after it; otherwise it is
   left out of B for steps 2 to 4 and the run goes after its older known
   neighbour or at the site (a repeat alone never makes a limited batch
   overlap `main`, so the batch still records its gap). Placed before it, events delivered now would sit
   below the room's newest event, its notification horizon and its preview,
   and away from the live end for good; placed after the neighbour that `main`
   already follows with it (a bootstrap chunk of the room's latest events
   that repeats the newest stored event at its end), the same. A gap (or
   nothing) right before the known event keeps the rule above: the run fills
   that gap (BB CR-W13-3). A run whose every event the server withheld while
   the account ignored its sender (`unignored_user`, 9.9: a user no longer
   ignored, an event sent no later than the last millisecond of the second the
   unignoring response's `Date` names) is not news of the stream: the server
   left it out of the stream and out of every page, so a bootstrap chunk or a
   sync computed after the Unblock carries it among events the stream did
   deliver. The repeated event anchors it like any known neighbour and the run
   goes right before it, in the server's order (the late snapshot after an
   Unblock, 2026-11-15); moved after it, the person's messages from the block
   would sit below newer ones at the end of the conversation for good.
3. **Merge sequences.** If B's known events lie in more than one sequence
   (for example `main` and an island), the island's items are re-keyed into
   `main` around the known anchor (O(island)), the island's facing gap is
   deleted and the island sequence removed.

   **The live end is always an anchor** (attack R2-INTEGRITY-01). Only a
   sync response's room timeline (an incremental batch or a skeleton event,
   applied under the position check of backbone 2.2) is merged at
   `MergeSite.liveEnd`, because only it is the newest contiguous run of the
   room's timeline as of the transaction that applies it; no `/messages` page
   is ever merged there, since a page fetched before interleaved sync commits
   is stale by construction (attack R3-INTEGRITY-02; repair no longer fetches
   pages, 6.9). So B always ends in `main`. When B contains `main`'s newest event, the rule
   above already applies. Otherwise every island holding a known event of B is
   spliced into `main` before step 2 runs: its items, oldest first and with its
   own facing gaps, are re-keyed after `main`'s last item, and the island
   sequence is removed. Its older facing gap becomes the live-end gap of step
   4 (below), and its newer facing gap is deleted when B's newest event is the
   island's newest event, because nothing exists after the live end; island
   events newer than B's newest event (fetched after the response was built)
   keep the newer gap after them, and the live end stays `sealed` until the
   next batch overlaps them. Then all of B's known events are in `main`, step
   2 places B's unknown runs next to them, and every event spliced or placed
   here is a first placement in `main`, evaluated once by PN's ledger (PN
   1.7.3). No sync batch or skeleton event can therefore end up in an island,
   and `main` can never show the events before and after such a batch as
   contiguous.
4. **Close or keep the gap.**

| Site | The gap (or live-end continuity) is closed when | Otherwise |
|------|-------------------------------------------------|-----------|
| `liveEnd` | `evidence == .streamContinuous`, or B contains the newest event `main` had before this batch; a gap left after that event (the trailing gap of a spliced island) is then deleted, since B reaches the live end | Insert a gap immediately after `main`'s previous last item (before B's first placed event, or before the oldest item of a spliced island) with `backward_token = prevBatch` (or, when an island was spliced, the island's own older backward token, which sits next to its oldest event), `forward_token = since` if the room was continuous else absent, `cause = limitedSync` (or `suspectedSkip` when the flag was `notLimited` or `absent` but B held `requestedLimit` events); `live_gap_seq + 1`. If `prev_batch` is absent (the spec's "no earlier events are available") no gap is created: when `main`'s last item is already a gap (a quarantine gap), that gap stays the live-end gap and B follows it; otherwise a `roomStart` boundary when B starts with `m.room.create`, else `visibilityLimit`, unless the room was continuous, in which case the gap gets only the forward token. When `main` holds nothing yet and B starts with `m.room.create`, a `roomStart` boundary goes there even with a `prev_batch` (tuwunel sends one): nothing is older than the room's creation. |
| `gap(G, .backward)` | B contains any event of the run older than G (overlap), or `bound == .toBounded` and `end` is absent | G stays older than B's oldest placed event with `backward_token = end`; if `end` is absent without a `to` bound: `roomStart` boundary when no older run exists, `visibilityLimit` when one does. A backward page that placed `m.room.create` right after G, with nothing older than G, makes G a `roomStart` boundary whatever `end` says (tuwunel gives the page that holds the creation an `end`; take-over page back, 2026-11-15) |
| `gap(G, .forward)` | B contains any event of the run newer than G, or `bound == .toBounded` and `end` is absent | G stays newer than B's newest placed event with `forward_token = end` |
| `island` | B overlaps an existing sequence (then step 3) | New island with gaps on both sides: backward token = `start`, forward token = `end` of `/context` |

5. **Receipts and threads.** Receipts whose event became placed get their
   `resolved_key` (11.1); thread replies are appended to their thread order
   (8.5). **Decryption.** In the same transaction, after redactions are
   settled (8.7), every stored and unredacted `m.room.encrypted` event the
   write brought, its bundled relating events included (8.9), goes to EI's
   decryption with the container room, which records a decrypted payload or
   an undecryptable row for each (EI 1.20). The sync batch does it in step 5g
   (`CryptoIngest.decryptRoomEvents`); every write outside the stream (a
   `/messages` page of any demand, a `/context` island, a fetch by ID, a
   `/relations` or thread page) does it in `FetchedEventSettlement`, through
   `FetchedEventPayloads` over `DecryptionService.decryptRoomEvents`. The refs
   are read back from the stored rows, so an event stored in another room or
   redacted in this transaction is never decrypted (C90). No path may store an
   encrypted event without either row: late keys find waiting events only
   through `undecryptable` (EI 1.20), so such an event would stay a
   placeholder whatever keys arrive (CR-W6-6).
6. **Marks.** `timeline` at `.room(id)`; `.event` for placed events.

Gaps never sit next to each other, and coalescing never gives a surviving gap
a new ID (attack R3-INTEGRITY-04). A gap that would be inserted beside an
existing gap (a live-end gap after a quarantine gap, a quarantine gap after a
live-end gap) is never created: the existing row keeps its `gap_id` and takes
the new gap's token on the new gap's side. When two existing gaps become
adjacent (a spliced island's older gap next to a live-end gap, an eviction gap
beside an older one), the older gap's row (the lower order key) survives under
its own `gap_id` and the other row is deleted. Either way the survivor keeps
the older side's `forward_token` and the newer side's `backward_token` (the
tokens nearest the known events on each side), the earlier `created_commit`,
and the newer cause; `LedgerReadModel` reports each deletion as (surviving ID,
deleted ID), and PN's `notify_gap_work` of the deleted gap is re-pointed to
the survivor in the same transaction, keeping its own `intent_id` (PN 1.7.7).
The notification gap fill never holds a gap ID across pages: it reads its
current gap from its work row, found by its own intent ID, before every page
(7.4).

Duplicates within B were removed by the normaliser; a known event inside B is
not an error but evidence. The algorithm is the same for every source, so a
pagination result can never be spliced differently from a sync batch (C45).

Worked cases (all property-tested against a reference model):

| Case | Result |
|------|--------|
| main `[D,E,F]`; empty non-limited sync with a `prev_batch` | Nothing recorded (no events, no gap). |
| main `[gap(P), D, E, F]`; `/messages from=P` returns `[A..F]` (newest first) | A, B, C inserted before D; gap closed by overlap: `[A,B,C,D,E,F]` (C45 test). |
| main `[...,F]`, live end continuous; sync limited with `[X..Z]` | `[...,F, gap(prev_batch, since), X, Y, Z]`. |
| proxy rewrote `limited: true` to `false` on a 10-event batch with limit 10 | Treated as no evidence: gap `suspectedSkip` recorded (C21 test). |
| sync contains only Fabric's own just-sent event after a gap | Own events are not in `main` until the server delivers them (12.6), so no false overlap: gap kept (C21 test). |
| `/context` result overlapping nothing | Island with two gaps; later back-pagination from main reaching an island event merges them. |
| main `[...,F]` continuous; island `[gap(s), E1..E10, I, J, K, gap(e)]` from a permalink opened while the sync was computing; sync limited with `[D1..D5, E1..K, L]` | The island is spliced after F; D1..D5 go before E1 and L after K: `[...,F, gap(s ⊕ since), D1..D5, E1..K, L]`; gap(e) is deleted (K's successor L is the live end); every event from D1 to L is a first placement in main and is evaluated once; the next batch `[M]` is appended after L (R2-INTEGRITY-01 system test). |
| as above but the island also holds M after K (fetched after the response was built) | `[...,F, gap, D1..D5, E1..K, L, M, gap(e)]`, live end `sealed`; the next batch `[M, N]` overlaps M, deletes gap(e) and appends N. |
| main `[...,P]` continuous; batch T1 for the room (response `next_batch` N1) quarantined (6.9); the gap fill runs before any further batch for the room | T1: `[...,P, gap(q: backward N1, forward since)]`, sealed. The fill's `/messages?dir=b&from=N1&to=since` returns T1's events (all 20 of a limited T1 and whatever lies before them since `since`), placed between P and the gap's newer side; the follow-up empty page without `end` closes q: `[...,P, T1's events]` (R3-INTEGRITY-01 system test). |
| as above, but T2 `[R1, R2]` (not limited, `prev_batch` T2p) arrives before the fill | T2: evidence `none`; its live-end gap would sit beside q, so q keeps its ID and takes `backward_token = T2p` (T2p is at or after N1): `[...,P, gap(q: backward T2p, forward since), R1, R2]`; the fill, which reads q from its work row, places T1's events between P and R1 in server order. A T2 without `prev_batch` creates nothing: q already covers everything before T2's `since`. |
| two consecutive quarantined batches T1, T2 (ends N1, N2) | `[...,P, gap(q: backward N2, forward since of T1)]`: one gap, the first ID, spanning both deltas. |

### 7.4 Pagination controller

```swift
/// Per-room, per-direction pagination with one request in flight per direction (owner only).
package actor PaginationController {
    /// Requests more history for a view; returns when the commit (or a typed failure) happened.
    package func paginate(_ request: PaginationDemand) async -> PaginationResult
}

/// Why pagination is wanted; decides budget, priority and the commit's `PaginationPurpose`.
package enum PaginationDemand: Sendable, Equatable {
    /// A visible gap in an open timeline, until `targetVisibleItems` displayable items are added.
    case visibleGap(GapID, targetVisibleItems: Int)
    /// One page of a `sync.notificationGapFill` intent (PN 1.7.7) into the gap its work row names now; any owner.
    case notificationGapFill(GapID)
    /// Fill the gap between the user's read position and the live end for exact counts (11.3); app only.
    case unreadGap(RoomId)
    /// Back-fill for search coverage (14.7); app only.
    case searchBackfill(RoomId)
    /// A focused view around an event; a link to an edit focuses its original (7.5).
    case focus(RoomId, EventId)
    /// Jump to date (9.9): `/timestamp_to_event`, then the focused-view path for the event it names as it is (an edit
    /// is not resolved), centring the nearest message.
    case focusDate(RoomId, ServerInstant, PaginationDirection)
    /// A thread gap at the top of an open thread view (8.5 "Filling"), until this many replies are placed, the gap
    /// closes, or the budget ends.
    case threadGap(ThreadGapID, targetReplies: VisibleItemTarget)
    /// A thread's first open (8.5 "First open"): seeds its order with one gap when the store holds none, then fills it.
    case threadStart(RoomId, root: EventId, targetReplies: VisibleItemTarget)
}

/// Per room and direction (timeline report mode 6).
package enum PaginationState: Sendable, Equatable {
    /// Nothing in flight.
    case idle
    /// One request in flight for this gap.
    case loading(GapID)
    /// A boundary was reached.
    case exhausted(Boundary)
    /// Failed; retried under `RetryPolicy` with the gap's attempt count, never in a tight loop.
    case failing(GapID, FailureClass)
}
```

| Rule | Detail | Failure mode |
|------|--------|--------------|
| One request per room and direction | Further demands for the same gap await the in-flight result. | timeline mode 6 |
| One controller per lease | A part outside the owner's assembly that pages (the app's timelines, `FabricHost`'s `paginate` line) attaches its controller to the lease through `AccountRuntime.leaseScoped` (PN 1.3.5), so every demand of the lease meets the same in-flight requests and the controller, which holds the lease's writer and readers, is dropped when the lease's teardown begins; a demand after that answers as if another process owned. | MP14, C14 |
| `to`-bounded | Backward requests carry `to = forward_token` when the gap has one (D5, D19); forward requests carry `to = backward_token`. | C44 |
| Progress required | A response whose `end` equals the request's `from`, or a token already used for this gap, with an empty chunk, is no progress: `fill = retrying` with backoff; three such responses make the gap `unavailable` (renders "history unavailable here", user retry resets). | timeline mode 4 |
| Empty chunks continue under budget | An empty chunk with a new `end` continues automatically up to 10 requests per demand, then waits for the next user scroll (visible "loading older history"). | synapse#13128 |
| Errors never mean "start of room" | Failures are `failing`; only the rules of 7.3 create `roomStart` or `visibilityLimit`. | timeline mode 4, server mode 7 |
| Visible items, not events | `visibleGap` continues until the target count of displayable items (7.8) is added or the budget ends; the request filter excludes nothing (filters would change continuity), page size 200 (a page holds several screens; 50 was used up within the next scroll, owner 2026-11-22). | timeline mode 7, PERF-08 |
| Stale results discarded | The commit checks `room_epoch` and that the gap row still exists with the same tokens; otherwise `discardedStale` (backbone 6.3). | timeline mode 3 |
| Origin | Commits are `.pagination(trace, purpose)` with the demand's purpose (backbone 2.3). Notification eligibility does not depend on it: every event a page first places after the room's notification horizon is evaluated once by PN's ledger, classified by age, whichever demand fetched it; pages into history before the horizon place nothing eligible (PN 1.7.3). A `visibleGap` page's candidates in the shown room are suppressed as viewed. No demand needs to own a gap: two demands racing for one gap produce one placement per event (unique slots) and therefore one evaluation (attacks R1-IC-01, R1-B1). | notify-once, C1, Law 5 |
| Notification gap fill | Intent kind `sync.notificationGapFill`, created by PN's ledger in the transaction that placed the gap (PN 1.7.7) through `createNotificationGapFill(room:gap:priority:)`; its payload holds the room only, and its idempotency key (room and the gap ID at creation) only deduplicates creation. `mustSucceed`, lane `.independent`, `userParking = .never`, at most 2 in flight per account ordered by `GapPriority`, executed by whichever process owns the account (the agent included). The order is applied where fills start, not only among fills already waiting for one of the 2 page slots: the kind's `startOrder(in:)` (5.2) returns `GapFillWorkSource.fillOrder(in:)`, PN's work rows by priority, then the older gap's work (smaller `origin_commit`), then intent ID, so the engine's 4 independent slots go to the most urgent fills and `GapFillThrottle` orders the at most 4 it started (PN-S48). The intent addresses its work only through its own intent ID (attack R3-INTEGRITY-04): before each page it asks `GapFillWorkSource.assignment(for:)` (below, implemented by PN over `notify_gap_work`), which returns the gap and priority that the work row carrying this intent ID names now, or `.ended` when no row carries it (the gap was closed by another demand, PN's continuation rule ended the work, or coalescing merged the work into another row that keeps its own intent); `.ended` succeeds the intent without a request, and the priority becomes `deep` after 2 pages (PN 1.7.7). Steps: `page` (remote, idempotent read, 100 events, from the assigned gap, `to`-bounded) → `record` (local: the merge commit with purpose `.notificationGapFill`, inside the room savepoint, after checking that the assigned gap still exists with the tokens the page used, else `discardedStale` and the next `page`; PN's ledger applies its continuation rule in that transaction: gap closed, gap `unavailable`, own join transition placed, oldest placed event older than 7 days, or 50 pages) → repeat. Every end is visible on the gap row, never a terminal intent failure (attacks R3-INTEGRITY-07, R3-NOTIFICATIONS-07): a definitive rejection (`permanent`), the progress rule's third non-progress response, and a merge that throws a non-fatal `StoreFailure` (rolled back to the room savepoint, a deterministic fault such as a quarantined room's) each set the gap `fill = unavailable` in the recording transaction (rendered "history unavailable here", user retry resets it; the last of these also records the room anomaly `quarantined`, 6.9, unless the room is already degraded), and the intent succeeds; transient classes retry under `mustSucceed`. DC keeps no page count. | attacks R1-B1, R1-P4, R2-NOTIFICATIONS-02, R3-INTEGRITY-04 |
| Lazy members | Pagination requests `lazy_load_members: true`; returned `state` goes to `member_profile_seen` (D7). | |
| Layout never requests | Views express demand through `TimelineRepository.requestOlder(windowID)`; there is no callback from layout to the network. | timeline mode 6 |
| Thread demands | The controller holds a `ThreadLoader` (built with it by `AccountRuntime.paginationController`, sharing the page exchange's settlement; the threads panel's own loader is 8.5's). `threadGap` runs one request per thread gap (further demands for it await the in-flight result) and pages until the gap closes, the target of replies is placed, or 10 requests were sent; empty pages with a new `next_batch` continue under that budget. A page that places nothing and whose `next_batch` is the gap's own newer side is no progress (`ThreadFill.noProgress`): nothing is written and the gap waits for a backoff instant; a failed request answers `threadFailing(gap, class)` and waits for the retry policy's delay; both instants and the attempt count are kept in the process, not in `thread_gap`. Thread gap IDs are their own type (`ThreadGapID`, `TimelineItemID.threadGap`), so a thread view can never send a thread gap's rowid as a room gap's. `threadStart` seeds a thread with no stored order (8.5 "First open") and then fills its gap as `threadGap` does; while another process owns the account it answers `threadNotStarted(.ownershipLost)`. | C89, timeline mode 4, 6 |

```swift
/// PN's notification gap work as the gap-fill intent sees it (declared in FabricSync, implemented by
/// FabricNotify over `notify_gap_work`, wired by FabricRuntime; backbone G2, 10.2). Keyed by the intent's
/// own ID, so coalescing, which can delete a gap, never strands a fill (attack R3-INTEGRITY-04).
package protocol GapFillWorkSource: Sendable {
    /// The work row whose `intent_id` is `intent`, read in a snapshot or inside the recording transaction.
    func assignment(for intent: IntentID, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> GapFillAssignment
    /// Every work row's intent, most urgent `GapPriority` first, then the older gap's work; the gap-fill
    /// kind's start order in the engine's scheduling snapshot (5.2, PN-S48).
    func fillOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IntentID]
}

/// What a notification gap fill should do next.
package enum GapFillAssignment: Sendable, Equatable {
    /// Fill this gap of the intent's room, scheduled at this priority.
    case assigned(gap: GapID, priority: GapPriority)
    /// No work row carries the intent's ID: the intent succeeds without a request.
    case ended
}

/// Scheduling order of notification gap fills (FabricSync; PN persists it in `notify_gap_work.priority`).
package enum GapPriority: Int64, PersistedCode, Comparable {
    /// A gap in a two-member room.
    case twoMemberRoom = 1
    /// A gap whose batch held a highlight.
    case highlightInBatch = 2
    /// Any other gap.
    case other = 3
    /// A fill that already placed 2 pages; runs after every other gap's first pages.
    case deep = 4
}
```

### 7.5 Focused views and islands

`TimelineRepository.focus(room:event:)` serves from the store when the event
is placed in any sequence. Otherwise it issues `GET /rooms/{roomId}/context/{eventId}`
(limit 20, lazy members) and merges the result as `MergeSite.island(focus:)`.
The focused window is a window over the same sequences: scrolling down from
an island paginates forward through its gap until it meets `main` and merges
(timeline mode 8, SEARCH-09). Opening the same permalink again is served
without a request.

A link may name an edit (`event_replacements.md`, "Permalinks"): the view resolves it to the original and shows
the original's newest content. The edit's cleartext `m.relates_to`, as the relations index stores it (an
encrypted edit's relation is cleartext too, so nothing needs decrypting), names the original: a window read
around a stored edit centres the original in the same snapshot, and only the original (when the store holds
the edit but has not placed the original, the read places nothing and the model asks DC, never centring the
edit, which renders no row of its own), `ContextLoader` places the original of a stored edit without a request
when it is placed and fetches it through its own `/context` when it is not, and an edit `/context` brought is resolved after its island commits, the original
then served from that island or fetched through its own `/context`; `FocusPlacement.event` is the event to
centre. The timeline model reports the outcome as one typed state, `EventFocus` (`placing`, `placed` with the
event centred, `notFound`, `forbidden`, `unavailable(class)`, `storeFailed`, `waitingForOwner`): an answer for an
anchor the window left is ignored, an `unavailable` answer is asked again once when the stream leaves `offline`
and by `retryFocus()`, `notFound` and `forbidden` only by the user, and an answer that another process owns the
account waits and asks once when this process owns it (ES 1.3.7). The surface renders the state (W14.5;
CR-W10-14).

### 7.6 Arrival

```swift
/// How an event first reached the store; recorded once in `event.first_arrival`. Diagnostic, audit and
/// call-history input only: notification eligibility is first placement after the horizon (PN 1.7.3),
/// and classification uses the placing transaction's evidence (PN 1.3.4), never this column.
package enum Arrival: Int64, PersistedCode {
    /// An incremental sync response whose observation window was `continuous` and at most 120 s.
    case liveSync = 1
    /// Any other sync response (window over 120 s or `unobserved`).
    case catchUpSync = 2
    /// The skeleton or a bootstrap chunk.
    case snapshot = 3
    /// `/messages` or `/relations` pagination.
    case pagination = 4
    /// `/context` or a permalink.
    case context = 5
    /// Fetched by ID (reply target, relation target, thread root).
    case fetchedById = 6
    /// A server search result.
    case serverSearch = 7
    /// A page of a `sync.notificationGapFill` intent (7.4). (Code 8, a repair fetch, is unused: repair no
    /// longer places events, 6.9.)
    case notificationGapFill = 9
}
```

### 7.7 Local echo in the timeline

Outgoing items (12) render after `main`'s live end in `outgoing.lane_seq`
order, with identity `.outgoing(txn)`. When the event is delivered by sync or
pagination and placed, the same transaction deletes the `outgoing` row and
links `event_txn`; presentation keeps the item identity through the link
(`TimelineItemID.outgoing(txn)` resolves to the placed event), so the row
moves to its server position without a flicker or a duplicate (sending report
mode 2). A sent item whose remote echo fell into a gap stays visible as
"sent" at the live end until pagination places it.

### 7.8 Timeline windows

```swift
/// A bounded, immutable window over one room's (or thread's) order, built by one reader query.
package struct TimelineWindow: Sendable {
    /// Items in order, at most `TimelineRepository.maxWindow` (400, pages of 100; backbone 9.1).
    package let items: [TimelineRow]
    /// Whether the newest item is the live end of a continuous stream.
    package let liveEdge: LiveEdgeState
    /// Freshness of the account's stream (6.3).
    package let freshness: StreamFreshness
    /// The store version the window reflects.
    package let version: StoreVersion
}

/// The live end as the window sees it.
package enum LiveEdgeState: Sendable, Equatable {
    /// The window ends at the continuous live end.
    case continuous
    /// The window ends at the live end but a gap at the live end is unfilled.
    case gapAtEnd(GapID)
    /// The window does not reach the live end.
    case notAtLiveEnd
}
```

| Rule | Mechanism |
|------|-----------|
| Bounded memory | Windows hold at most 400 drawn rows, read in pages of 100; moving the anchor re-queries; far rows are dropped from memory, not from the store (timeline mode 13). A window's size is counted in the rows the list draws, not the stored rows behind them: a window that draws more than 300 rows moves, keeping 300; one that draws fewer grows (a page plus as many stored rows again as drew nothing), so a stretch of joins and leaves folded into one line, or hidden, is read through until the window draws enough, reaches the end of what is stored, or holds 10,000 stored rows (`TimelineRows.storedCap`), where it stays and the list offers to move it on with a row at that end ("Older messages", "Newer messages", DESIGN 3.8.1). |
| One query per window | `SELECT ... FROM timeline_item JOIN event ... LEFT JOIN event_effective ... WHERE sequence_id = ? AND order_key BETWEEN ? AND ? ORDER BY order_key`, plus one query for decrypted payloads (EI reader) and one for reaction aggregates of the window's events (PERF-07). |
| Displayable items | `DisplayRules.classify(event, effective, thread)` decides shown, hidden (collapsed into a run summary row), or thread-only; hidden runs never count toward pagination targets. An edit is hidden by its cleartext `m.relates_to` (encrypted or not) unless its `event_relation` row is invalid for a reason other than `targetNotStored`, and then it is shown as an ordinary message (spec: invalid relations are shown independently); a membership event follows the `m.room.member` transition table as DESIGN C11 gives it (previous membership from `unsigned.prev_content`, `leave` when absent), with no row for its no-change and must-never-happen cells (CR-W14-39, CR-W14-40). |
| Gaps rendered | A gap is a row; no window ever presents events on both sides of a gap as contiguous (C44). |
| Anchors | Presentation keeps scroll position as (item identity, offset); windows are diffed by identity (timeline mode 5, mode 10). |

---

## 8. Relations and aggregations

`RelationsIndex` (perEvent) maintains every aggregate from relation rows, for
events from every source, whether or not the target is stored.

### 8.1 Relation rows

For each stored event with `m.relates_to` in its outer content (for encrypted
events the relation stays in cleartext, spec `m.relates_to`), one
`event_relation` row: target, type, sender, annotation key and normalised key,
validity, `order_ts`. Sources: sync, pagination, context, fetch by ID,
relations endpoint and bundled relating events (8.9). Outgoing relations are
not given fake events: `RelationsIndex` reads `outgoing` rows (input
`outgoing`) and folds them into the aggregates as provisional contributions
(`reaction_aggregate.own_txn`, `event_effective.pending_edit_txn`), which win
over confirmed rows for display because they are the user's newest intent;
when the real event arrives, the same transaction removes the `outgoing` row
and the real relation row takes over (relations mode 2). Reply relations
(`m.in_reply_to`) are not aggregates and are read at render time (8.6).

Inputs. The index's per-event rows (relation row, thread assignment,
effective content) exist exactly for the stored events that have entered
their room's timeline: `event.timeline_entry = entered`, set by every timeline
writer (`EventRowInsert`: sync timeline, pagination, context, fetch by ID,
relations endpoint, bundled relating events), also for an event a state block
stored first. A state block (a sync `state` or `state_after` section, a
repair snapshot) records state without entering the timeline
(`timeline_entry = stateOnly`), so a state-only event has no rows until a
timeline writer stores it, for example by back-pagination, which marks
`timeline` at the event. `apply`, `rebuild`, the chunked rebuild and the audit
digest select inputs through one definition (`RelationEvent.asInput`), so a
state snapshot never leaves the audit a mismatch
(`stateSnapshotThenTimelineLeavesTheAuditNoMismatch`), and a state event a
snapshot stored gets its rows once a page the timeline merge stores carries it
(`stateBlockEventThenPaginatedPageEntersTheRelationsIndex`). A state-only event is
still read as a relation target (validity, thread inheritance), like any
stored event.

### 8.2 Validity

| Relation | Valid when |
|----------|------------|
| `m.replace` | Same room, same sender as the original, same type, neither has `state_key`, the original is not itself an `m.replace`, the decrypted replacement has `m.new_content` (D20). Until the replacement decrypts, its row is `pendingDecryption` and does not apply. |
| `m.annotation` | A key is present; one per (sender, target, key) counts (duplicates keep the first by `relating_nid`). |
| `m.thread` | The target is not a state event; validity is not withdrawn when the root is unknown. |
| any | Becomes `redacted` when the relating event is redacted. An `m.annotation`, `m.replace` or `m.reference` whose redacted form no longer carries the relation (an encrypted event keeps no `m.relates_to`) is recorded in `redacted_relation` by the transaction that applies the redaction, and its row is computed from that record: rel_type `unknown` with `raw_rel_type` as sent, no key, `order_ts` 0 and the redaction as its target, so the timeline, programs and the date search leave the event out instead of drawing a deleted message (owner report R19), and every rebuild, from nothing included, writes the same row. An event this store first received already redacted, and one whose redaction an older build applied, have no record and still show as deleted messages. |

Every relation also needs its relating event in the target's home (the room
the target is stored in, else the room it was first named from); a row of
another room is `invalid(crossRoom)`. So every aggregate of a target (edits
8.3, reactions 8.4, thread summaries 8.5) reads only the rows stored under the
target's home (`ReplacementInputQuery`, `AnnotationInputQuery`,
`ThreadReplyInputQuery`, each bound to the home from `EventHomeQuery`): a row
of another room that still says valid is stale until that room is repaired,
and `apply`, the chunked rebuild and the whole-room rebuild, which groups the
home's own rows, all ignore it
(`applyIgnoresAStaleAnnotationRowOfAnotherRoom`,
`chunkedRelationsRebuildIgnoresAStaleThreadReplyRowOfAnotherRoom`).

### 8.3 Edits and effective content

`event_effective.edit_nid` = the valid replacement with the greatest
(`order_ts`, event ID) (D20), among the replacement rows stored under the
original's own room: a valid replacement always lies there, so a row of another
room that still says valid is stale until that room is repaired, and `apply`,
`rebuild` and the chunked rebuild all ignore it; `content_version` hashes the original's raw (or
redacted) form, the edit's raw and the decryption versions of both, so every
consumer (summary preview, search, notification body) detects staleness by
comparing versions. A redacted original makes its edits irrelevant (the event
renders as redacted); a redacted edit reverts to the next valid edit
(relations mode 1, mode 4).

### 8.4 Reactions

`reaction_aggregate(target, key_norm)`: `count` = distinct senders over valid
rows plus the user's outgoing reaction if any; `own_relating_nid` or
`own_txn` = the user's reaction for removal (removing an outgoing one cancels
it, 12.7); `first_order` keeps key order stable. Local and remote echoes never
double-count because the outgoing contribution disappears in the transaction
that stores the real reaction (relations mode 2, mode 3). Keys are grouped by NFC with variation selectors removed;
the original key is kept for display and for redaction. Only the annotations
stored under the target's home count (8.2), and the group's display key is the
first of those, never a stale row's of another room. Each row records that
home (`reaction_aggregate.room_nid`); when it is stale (the target's event was
stored in another room after it was first named), `apply` and the chunked
rebuild rewrite the rows under the current home even when the counts are equal
(`applyMovesEqualAggregatesStoredUnderAStaleHome`).

The user's own reactions (CR-W12-77, `event_annotations.md`, `m.reaction.yaml`):
every outgoing key goes through `ReactionKey.outgoing`, which appends U+FE0F to
a key that is exactly one code point listed with an emoji presentation sequence
(`EmojiPresentationBases`, generated by `scripts/gen-emoji-variations.rb` from
Unicode's `emoji-variation-sequences.txt` stored at
`Tests/Fixtures/unicode/`, without the ASCII keycap bases) and leaves every
other key as given. Presentation's `OwnReactionMark` carries `reacted(EventId)`
or `sending(TransactionId)` from `own_relating_nid` or `own_txn`.
`RoomActions.react` sends nothing for a key whose group already holds the
user's reaction (confirmed, or outgoing among the store's rows, the inbox and
this process's submissions); `toggleReaction` takes such a reaction back
instead (12.7). A confirmed reaction whose redaction is queued or sending
counts as taken back, so toggling again queues a new annotation behind the
redaction on the room's lane; should the redaction be refused, the server's
`M_DUPLICATE_ANNOTATION` settles that annotation as done (12.4), so the user
never holds two annotations with one key.

### 8.5 Threads

| Element | Definition |
|---------|------------|
| Thread assignment (`event_thread`) | An event with its own `m.thread` relation is in thread(root). A relation of another type (edit, reaction, reference, redaction target) inherits its target's assignment; while the target is unknown the event is `unresolved(waitsOn: target)` and is resolved in the transaction that stores the target (index `event_thread_waits`). A thread root is in `main`. Everything else is `main`. (relations mode 6, unread U3) |
| Thread order | `thread_item(root_nid, order_key, kind, event_nid, gap_id)` and `thread_gap(gap_id, root_nid, from_token, to_token, fill, attempts)`, a per-thread persisted order with the same `OrderKey`, merge algorithm (7.3) and gap model. |
| Live appends | A reply in a sync batch is appended to its thread's end when the thread's `continuous_through` equals the room's last gap-free position (`thread_state(root_nid, continuous_through, room_gap_seq)` against `room_meta.live_gap_seq`); otherwise a thread gap is inserted first with `to = continuous_through` and `from` = the current batch's `next_batch`. |
| Existence | A thread exists when one reply is known (a valid reply row stored under the root's home, 8.2); `thread_summary` is maintained without the root. A missing, undecryptable or invisible root renders as a placeholder that can be fetched by ID (C89): the thread list reads each root as a reply's quote is read (8.6), shows a missing one as `ReferencedEvent.missing` and asks the account's loader for it (8.8, CR-W10-7). |
| First open | A thread view whose thread has no stored order (no `thread_state` and no `thread_item`: its replies came only through `/threads`, `/messages` or a bundle, or the thread is older than the first sync window) reads no row and no gap, and the model sends `PaginationDemand.threadStart` once, with no action of the user's. DC seeds the order in one fenced write: an open `thread_gap` whose `from_token` is the stored sync position (`sync_position.token`) and whose `to_token` is NULL, its `thread_item` at major 1, and `thread_state` with `continuous_through` = that token and `room_gap_seq` = `room_meta.live_gap_seq`, so the next live reply of an unchanged live end appends after the gap as "Live appends" does. The write re-checks that the thread has neither state nor items, so a live append that committed first wins and no second gap is placed (`ThreadSeed.alreadyOrdered`); a store without a sync position seeds nothing. The gap is then filled as below; a guest's `/messages` route fills the seeded gap the same way (CR-W5-17). |
| Filling | `GET /rooms/{roomId}/relations/{root}?dir=b&recurse=true&from=..&to=..&limit=50`, without `rel_type`: `m.thread` would filter out the relations to the thread's events (`_index.md` "Relationships between events"), so the reactions, edits and redactions of back-filled replies come with them; a server before v1.10 ignores `recurse` and still returns the direct replies (sync tokens are valid `from`/`to` for `/relations`, relations.yaml). Driven by an open thread view's `PaginationDemand.threadGap` (7.4) or `threadStart`: `from` is the gap's newer side, `to` its older side when known. Every returned event is stored unplaced (`FetchedEventSettlement.storeUnplaced`; a relation inherits its target's thread and feeds the relations index); the page's replies (cleartext `m.relates_to` `m.thread` to the root) not yet in the thread are placed oldest first right before the gap's newer side; the gap closes when the page reaches a reply placed on its older side or names no `next_batch`, otherwise `next_batch` becomes its newer side, and a page of relations alone with a new `next_batch` is progress; a page that places nothing and repeats the newer side is no progress. The commit checks the gap still has the tokens the request used. A guest fills a thread gap through `/messages` instead (9.10). |
| Thread list | `GET /rooms/{roomId}/threads` results (`include=all`, paged by `next_batch`) are stored as events (roots, unplaced) and `thread_summary` rows from the reply bundled in each root; list order is `thread_summary.activity_commit` (latest reply's commit), never timestamps (relations mode 7). The list leaves out ignored users at read time (9.9, CR-W12-78): `ThreadRootsQuery` skips roots whose stored event an ignored user sent (a root the store lacks stays until fetched), a thread whose every reply is ignored has no shown reply and is skipped, and threads are ordered by the shown summary's activity (the newest shown reply's commit), so an ignored reply never moves a thread up; since a shown activity is never later than the stored one, the read takes stored roots a page at a time and stops once its page is full and the next stored activity is not later than the page's last, looking through at most 4 pages; `ThreadListDefinition` listens to `accountData` marked at its room, so a change of the ignore list alone re-reads it. The lease's `ThreadLoader` is built by `AccountRuntime.threadLoader(sender:time:)`, decrypting through the lease's own decryption service, and kept with `leaseScoped`; the threads panel's `ThreadListModel` asks it through `ThreadHistoryRequesting` (the app's `LeaseThreads`) when it opens, page after page until it fetched its 100 rows or the server has no further page; while another process owns the account the request answers `notOwned` and the panel shows the store's threads (CR-W5-8). Tested against tuwunel by `threadListPagesTuwunelsFiftyRootsThenTheLastStoringEachUnplacedWithItsSummary` [T N P]. |
| Main timeline | Rows in thread(root) are not shown in `main` windows; the root shows its summary. An undecryptable root affects only its own row. |

### 8.6 Replies

A reply renders from `m.relates_to.m.in_reply_to.event_id` through
`EventLoader` (8.8): placed or unplaced stored event, else a placeholder while
fetching, or an explicit state (`undecryptable`, `redacted`, `notFound`,
`forbidden`). Received reply fallbacks are stripped by FabricRichText and
never used as the quote (relations mode 9). Previews are computed at render
time from the store, so a later edit or redaction of the target is reflected
everywhere (C90).

The target is read from the event's clear content only: an encrypted event's
relation is its cleartext `m.relates_to`, and a copy inside the payload is
ignored, also when there is no cleartext copy (spec "Forming relationships
between events"; EI S7 removes it from the stored payload, CR-W10-10); a thread event's
`m.in_reply_to` with `is_falling_back: true` is the fallback for clients
without threads and quotes nothing. The timeline's snapshot reads the target in
the row's own hop (`KnownFetch.read`: the stored event in the row's room, else
the `event_fetch` outcome), so a row's `ReplyMark.to(ReplyQuote)` carries
`ReferencedEvent.shown` (the target classified as its own row would be, edits
applied, its own reply not followed), `.notShown`, or `.missing` with
`fetching`, `notFound`, `forbidden` or `unavailable`. After a frame is applied
the `TimelineModel` asks the account's loader (`EventFetching`) for each target
that is `fetching` or `unavailable`, at most one request of its own in flight per
target; the stored answer reaches the quote as a commit, and a remembered
`notFound` or `forbidden` is never asked again (CR-W10-7).

### 8.7 Redactions

Applying `m.room.redaction` (or `redacts` in content for room versions that
moved it), in the transaction that stores the redaction or its target:

1. If the target is stored: replace `event.raw` with the room version's
   redacted form (`RoomVersionRules.redact`), set `redaction = redacted`,
   `redacted_by`; delete the target's decrypted payload through
   `DecryptionService.eventRedacted` (EI 1.20); mark `redactions` at
   `.event(room, target)`.
2. If the target is unknown: store the redaction; when the target arrives it
   is stored already redacted (no unredacted copy is ever written).
3. Projections then: relation rows of the target become `redacted` (edits,
   reactions, poll responses lose their effect), effective content of the
   edited original reverts, summaries re-select the latest event, search
   deletes the target's index rows, the ledger withdraws its notification (PN),
   counts recompute.
4. Redacting `m.room.encryption` leaves `room_encryption` encrypted and sets
   `downgrade` (C90, C62).

### 8.8 Fetch by ID

```swift
/// Store-backed, single-flight loader for events referenced but not stored (relations mode 8).
package actor EventLoader {
    /// Returns the stored event, or fetches it once; concurrent callers share one request.
    package func load(_ event: EventId, in room: RoomId) async -> EventLoad
}

/// The outcome callers render.
package enum EventLoad: Sendable {
    /// Stored (now or already).
    case stored(StoredEventRef)
    /// The server answered 404.
    case notFound
    /// The server answered 403.
    case forbidden
    /// Still failing; retried under the `bestEffort` profile.
    case unavailable(FailureClass)
}
```

The loader (owner only) reads `event` first, then `event_fetch`; a request is
issued only for an ID with no row or a `failing` row whose retry instant
passed; a found event is written as an `event` row (`Arrival.fetchedById`,
unplaced) and every outcome (`stored`, `notFound`, `forbidden`, `failing`) as
an `event_fetch` row. Concurrency: 2 per room, 6 per account. Nothing on the
first-frame path awaits the loader; a process that does not own the account
renders placeholders until the owner has fetched.

The lease's loader is the account runtime's (`AccountRuntime.eventLoader(sender:time:)`):
the lease's readers and writer, with `FetchedEventSettlement` decrypting through
the lease's own decryption service (EI 1.20), so a fetched encrypted event gets
the reason and key request sync would give it. The app keeps it with
`leaseScoped` (`LeaseEventLoading`, the `EventFetching` of every timeline and
thread list of the account), so all views share one single flight and one set of
slots and none holds the writer of an ended lease; a fetch asked while another
process owns answers `unavailable(.ownershipLost)` and stores nothing, and the
view asks again at a later frame (CR-W10-7).
The thread list hands the roots it lacks to `MissingEventFetches`, which fetches
each in the background, so no read of the list waits on a request, and asks
again for one that answered `unavailable` after the `bestEffort` backoff of its
attempt (capped at 600 s) on the process's continuous clock: a failed root is
never left a placeholder for good, and the loader's retry instants still decide
whether a request goes out. A read that still wants a root whose fetch waits out
its backoff asks the loader once more beside the waiting retry, which keeps its
place in the backoff, so the retries stay 2 s, 4 s, 8 s ... 600 s apart however
often the list is read. The timeline's reply quotes, the Pins tab and the server
notices banner fetch what they lack the same way.

### 8.9 Bundled aggregations

Bundled `unsigned.m.relations` are hints. Relating events present in bundles
(`m.replace` latest edit, `m.thread.latest_event`) are stored as events with
the container room ID and enter the same decryption and relation paths
(relations mode 10, 12). Bundled counts (`m.thread.count`) are kept in
`thread_summary.server_count` and displayed as approximate only when larger
than the locally known count. A bundle never resurrects a relation Fabric has
seen redacted.

### 8.10 Polls and other typed folds

Polls (`m.poll.start`, `m.poll.response`, `m.poll.end` and their unstable
names), location beacons and similar are folds over `event_relation` rows of
type `m.reference` for the target, computed by a repository query when
displayed (bounded by the number of responses), using the same validity and
redaction handling. They never write into timeline positions (relations mode
11). Poll responses and votes are classified as not unread (11.2). `PollFold`
leaves out the references an ignored user sent before choosing each voter's
latest response (9.9, CR-W12-78); the poll's own sender is never left out, so
an end event keeps ending the poll.

The fold counts by MSC3381, which the stable spec has not taken in: an end
counts from the poll's sender or from a member whose power reaches the room's
`redact` level and the `m.room.redaction` event level (read from the room's
current power levels; while they are unknown only the sender's end counts), and
the earliest valid one by `origin_server_ts` ends the poll; only responses sent
at or before the end's `origin_server_ts` count; each voter's latest such
response counts even when invalid; its selections are cut to `max_selections`
(one when absent or below one) before a repeated answer counts once, and a
response naming any answer the poll does not offer (answers past the twentieth
included) is spoiled whole. The account's newest queued response (`outgoing`
kind 12) is its vote while the poll is open: the counts follow it at once and
the poll reads it as being sent, or, when its send failed, keeps the counted
vote and says the new one was not sent. Fabric sends votes and ends in the
unstable spelling, since no room version supports extensible events, and
reads both.

---
## 9. Rooms, membership, invites, spaces, DMs

### 9.1 Own membership

```swift
/// The user's own membership in a room, driven only by own m.room.member events and definitive outcomes (rooms M3).
package enum OwnMembership: Int64, PersistedCode {
    /// Joined.
    case joined = 1
    /// Invited; stripped state in `room_invite`.
    case invited = 2
    /// Knocked; stripped state in `room_invite`.
    case knocked = 3
    /// Left (or rejected, or kicked).
    case left = 4
    /// Banned.
    case banned = 5
    /// Never joined: a world-readable, unencrypted public room of the own server's directory, stored so search covers
    /// it (`OutsiderRooms`, `PublicHistoryReading`; owner 2026-11-22). In no list, notifies nothing, refuses every send,
    /// shares no keys; a join moves it to `joined` through the rows below.
    case outsider = 6
}
```

| Input | Transition |
|-------|------------|
| Own `m.room.member` in `state_after`, legacy state or replayed timeline | To the event's membership. A section without an own member event keeps the current value unless the section contradicts it, which raises `ownMembershipMismatch` and a targeted `GET /rooms/{roomId}/state/m.room.member/{self}` before changing anything (C49, M3). The sync engine reads it before the transaction of the unit that holds the room (`RoomStateIngest.needsOwnMembershipRead` over a reader snapshot, then the read for each such room), and the room's transaction applies the read as definitive, so the transition commits with the delta's timeline and PN's join horizon sits below the delta's events and gap (PN 1.7.3; a join read back only after the delta was placed set the horizon above them, and the post-join events behind the gap were never filled or notified: W13.1's `lazy-everywhere` sweep, PN-S6c; BB CR-W13-4). A read that fails, or reads no membership, leaves the mismatch to the transaction, which changes nothing and queues the intent read `sync.verifyOwnMembership`. The read's membership is applied as definitive (the row below), and only while the room still holds the membership the mismatch saw, so an own member event the stream delivered meanwhile is never overwritten by an older read; a 404 or 403 reads as `left` (BB CR-W13-3). |
| Section `invite`/`knock` (stripped) | `invited`/`knocked`; `room_invite` replaced; dismissal kept only if the digest matches. |
| Intent outcome (join, leave, reject, knock) recorded definitively | The matching value, applied locally at once (Law 16: "applies its own membership changes locally"), with the same epoch increments and, for a join, the same live-end seal as a synced transition (below); sync later confirms. |
| Skeleton without the room (6.8) | `left` after `GET /joined_rooms` confirms. |

A refused request to join is a `leave` another user sent over the account's
`knock` (`_index.md` "Knocking on rooms": a knock is rejected by kicking the
user). `RoomFacts.knockRefusal(of:in:)` reads it for DESIGN 3.16.2's directory
row and [C60]'s bar: the previous membership is the one the own member event's
`unsigned.prev_content` states, else the one the store held when the leave was
applied, which the knock's stripped state no longer shows afterwards, so the
ingest of that transition records it in `refused_knock` (`KnockRefusals`, the
rule `HeldRooms` applies to removals, 10.5). Every other own-membership
transition of the room deletes the row, and a membership decided with no own
member event names no sender, so it never records one.

A transition into `joined`, `invited` or `knocked` from any other value
increments `membership_epoch` and `room_epoch`. Entering `joined` in an
incremental batch (rooms seeded by a skeleton get `summaryTypes` coverage and
the bootstrap job instead) seals the live end (`live_state = sealed`, so the join's batch is
appended after a gap), sets `state_coverage = stale(epochChanged)` and member
coverage partial. If the join's state block carries `m.room.create`, it is a
complete snapshot (D24): applied with snapshot semantics (in state parts when
large, 6.4), it sets `state_coverage = full` and member coverage complete in
the join's final part, and no refresh runs, so a 40,000-member join is
downloaded once, not twice (attack R2-PERFORMANCE-01). Otherwise the join's
state section counts as a delta only, and a state refresh (`GET /state`, the
repair procedure's `fetchState` and `applyState` steps with their
`snapshotMissing` refetch, 6.9) runs as intent `sync.refreshRoomState`. The
same refresh runs when a delta's `state_after` lags its own timeline for any
state key (6.10). Leaving
seals the live end. Previous-epoch events, receipts and the timeline remain
(history the user saw); no previous-epoch derived value is read without being
recomputed, because every derived value is a projection over the current rows
(sync report mode 10).

Entering `joined` with a limited timeline always records a gap item at the
live end before the join's batch (7.3 `liveEnd`, the live end being sealed),
also for a room whose main sequence is empty (for example invite then join:
the gap is the sequence's first item). A join applied locally from an intent
outcome seals the live end the same way, so a limited sync that follows it
records the same gap. The only exception is the one of 7.3: a batch without
`prev_batch` has nothing earlier to fetch and gets a boundary instead. PN's
join horizon sits just below the live end at the transition (PN 1.7.3), so
this gap lies after the horizon and gets PN's notification gap fill, which
places the post-join events hidden behind it (round 2: R2-NOTIFICATIONS-01).

Own join classification. For every own `m.room.member` event with membership
`join` placed in `main`, DC records an `OwnJoinKind` (PN 5.1), exposed as
`PlacedEvent.ownJoin` through `LedgerReadModel` (21.1): `transition` when the
previous own membership was not `join` (from the event's
`unsigned.prev_content`, else the stored previous own member event that
`unsigned.replaces_state` names, else the user's nearest earlier own member
event placed in the same sequence with no gap between the two,
`AdjacentOwnMember`: items adjacent without a gap are contiguous in server
order, 7.3, so that event is the state the join replaced),
`profileChange` when it was `join`, and `unclassified` when no source is
available. Both unsigned fields are bookkeeping a server may leave out; a
join's batch carries the own invite before the join whenever it reaches back
that far, so the third source classifies the join of an invite accepted here
or elsewhere on such a server (W13.1's `spec-minimum` sweep, PN-S52; BB
CR-W13-4). PN raises its join horizon only at a `transition`, and
`ReadPosition`'s own-join term uses only transitions (11.3).

### 9.2 Invites and knocks

`Invite` is its own value built from `room_invite.stripped`: room name,
avatar, canonical alias, encryption, join rule, topic, the inviter's member
event and the commit it arrived in, with non-empty fallbacks (inviter display
name, then inviter ID, then room ID). Invites from users in `ignored_user`, or
blocked by `m.invite_permission_config`, are hidden from the list and the
ledger (PN reads the same predicate): `InviteVisibility.of(inviter:in:)`
(FabricSync) answers `shown` or `hidden(.ignoredInviter | .invitesBlocked)`,
`RoomListOrder` excludes a hidden invite (`ListExclusion.ignoredInviter`,
`.invitesBlocked`) and PN suppresses or withdraws its candidate (PN 1.7.3,
1.7.8). A blocking setting covers invites the server still delivers and
invites already stored; when a newly synced `m.invite_permission_config` turns
blocking on or off, the head writer marks `accountData` at every room with a
`room_invite` row, so the list re-evaluates them (4.2). Accept and decline are intents that work
offline (queued). A decline answered with `404 M_NOT_FOUND`/`M_UNKNOWN`, or an
accept answered `403` after the inviting server forgot the invite, offers
"dismiss locally", which writes `invite_dismissal` with the invite digest;
the invite reappears only when a new invite (different digest) arrives (M3,
M12).

### 9.3 Member lists

| Rule | Mechanism |
|------|-----------|
| Completeness is a value | `RoomFactsSource.members(room)` returns `MemberSet { members, completeness: Completeness }` (backbone 5.5). |
| Encryption recipients need complete | EI's recipient computation calls `members(room)`; on `partial` the send intent runs `fetchMembers` (`GET /rooms/{roomId}/members?at=<stored token>`, D12) before its encrypt step (C17, C85). |
| Display may be partial | Member lists show partial data with a "loading all members" state and fetch on open: the member list's first read of a partial list, and the first `@` query of a composer, submit the command `sync.loadMembers` (CR-W6-19), whose import queues the intent `sync.loadMembers(room)` unless the list is complete (idempotency key `members:<room>`, so a request while one is live reuses it). The intent plans like `sync.resolveSenders` (the stored token as `at`, the pending commit as the stream-wins bound, `room_epoch` and `live_gap_seq`), reads `GET /rooms/{roomId}/members?at=<stored token>` (D12) with no size ceiling into its spill file, and writes the member events in bounded parts of at most 2,000 events or 2 MiB (`SnapshotChunkLimits.standard`, the snapshot chunks of 6.9's repair; not the sync segment's state parts of backbone 2.1, which are 500 state events or 512 KiB), each its own transaction with the stream-wins rule, so a 40,000-member room never holds a long transaction; every part first checks the room's epochs and its member coverage commit (6.7) and plans again when they moved, a plan while a stream delta of the room is being applied in state parts goes to `awaitParts`, whose readiness wait ends at the commit that ends the parts (or after 30 s, when it looks again), and plans then, so a list opened during the parts completes after them (6.7), a missing or malformed spill file plans again, and only the last part marks the list complete and settles the room's pending sender lookups, so no reader takes a half-written list as complete. The spill file is deleted after the last part committed. |
| One query, precomputed names | `MemberRepository.page(room:filter:range:)` is one SQL query over `room_member` joined with `member_display`; disambiguation is computed on write by `RoomSummary` for colliding names only (M13). |
| Banned members page cheaply (CR-W12-73) | `RoomFacts.bannedMembers(of:from:size:in:)` (`Sources/FabricSync/Rooms/Admin/BannedMembers.swift`) lists the members whose current member event is `ban`, newest ban first (ties by user ID), each with the name from before the ban (the ban's `displayname`, else `unsigned.prev_content`'s), its `reason`, its sender and its server timestamp, in keyset pages of `BannedPageSize` (1 to 500) from a `BannedCursor`; it seeks `room_member_by_membership` to the room's bans, so its cost follows the bans, never the members, and it carries the member list's completeness. Room Settings' Banned People reads it (DESIGN 3.18.8). |
| Senders outside current state | Timeline rows resolve sender names and pictures from `room_member`, then `member_profile_seen` (D7), then the user ID while a lookup is pending. `member_profile_seen` keeps the newest member event by `origin_server_ts`, never the newest response: a page scrolled back to carries each sender's member event as it stood then, which never replaces a newer one; a lookup's answer (no event) is the member's state when asked and no page replaces it. Every reader names the person alone (`PersonName` takes the stored ` (user id)` off); what tells two people apart is drawn beside the name, never inside it, and decided in one place (`PersonAsides`): the user ID while another member present in the room shows exactly the same name, the person's server for a look-alike from another server than the account's, nothing between two people of the account's own server. A person who left, was removed or was banned keeps the last name their member events carry (`DepartedMemberName`) and the picture of their last membership (the newest of their member events, or its `unsigned.prev_content`, that is a join or an invite: a picture removed before leaving stays removed), as their profile card shows them. Notifications (`EventReads.senderLabel`) and search cards name a sender through the same reader (`RoomSummaryRead.memberName`), from what this Mac holds; a notification never asks the server for a name while it is posted. A server search asks for the senders' profiles with its results (`event_context.include_profile`; Synapse gives them, tuwunel does not), keeps each as display knowledge tied to its result's event (a newer member event is never replaced by it), and asks `GET /rooms/{roomId}/state/m.room.member/{userId}?format=event` for a result's sender it still cannot name, at most 12 per page and 4 at a time, before it lists the page. |
| Unknown senders are resolved (attack R2-PERFORMANCE-02) | In a room whose member coverage is partial, an incremental response never re-sends an unchanged member event (D22), so a sender who joined before the skeleton would stay a raw ID forever. The transaction that places an event whose sender has no `room_member` and no `member_profile_seen` row inserts `sender_lookup(room, user, pending)` (once per pair, `ON CONFLICT DO NOTHING`) and ensures one `sync.resolveSenders(room)` intent (idempotency key `senders:<room>`, lane `.independent`, profile `userVisible`, `userParking = .never`, any owner, the agent included). The intent fetches, for a room whose joined-count hint is at most 500, `GET /members?at=<stored token>` once (which makes the room's coverage complete, after which non-lazy deltas keep it complete, 6.7); for a larger room, `GET /rooms/{roomId}/state/m.room.member/{userId}?format=event` for each pending sender (the `format` parameter, spec v1.16, returns the whole event; tuwunel supports it), at most 4 in flight per account (attack R3-PERFORMANCE-11). A found member event is current state: it is written to `room_state` and `room_member` with the stream-wins rule of 6.5 (a key the stream wrote after the request was issued keeps the stream's value), so `RoomSummary` recomputes `member_display` and every surface renders the name. A server that ignores `format` returns only the content, which has no event ID for `room_state.event_nid`: that answer is display knowledge and is written to `member_profile_seen` with its content and no event (3.2), recorded `resolved`, so the name renders without pretending to be current state. 404 records `notMember` (the sender left; `member_profile_seen` from pagination may still name it). The lookup is O(new unknown senders), single flight per (room, user), and never repeated for a pair. `LedgerReadModel` reports a sender label as `Knowledge<SenderLabel>`: `.unknown(.partialData)` while its lookup is pending, so PN decides how a notification waits for or updates the name (PN 1.7.10). |

### 9.4 Encryption state

```swift
/// What the store knows about a room's encryption (backbone 5.5; C62, C86, C94).
package enum RoomEncryption: Sendable, Equatable {
    /// No authoritative source has been seen.
    case unknown
    /// A complete snapshot or the state endpoint showed no valid m.room.encryption.
    case unencrypted(confirmedBy: EncryptionEvidence)
    /// A valid m.room.encryption was seen; this case is never left.
    case encrypted(EncryptionSettings, downgrade: DowngradeObservation)
}
```

| Observation | From `unknown` | From `unencrypted` | From `encrypted` |
|-------------|----------------|--------------------|------------------|
| Valid `m.room.encryption` (any source, including the timeline) | `encrypted` | `encrypted` | unchanged (settings of the first event kept; a later event with a different algorithm is ignored for sending and logged) |
| Complete snapshot without the key, or `GET /state/m.room.encryption/` answered 404 | `unencrypted` | `unencrypted` | `encrypted(downgrade: .encryptionStateMissingOrInvalid)` |
| Invalid `m.room.encryption` content, redaction of it | `unknown` | `unknown` | `encrypted(downgrade: ...)` |
| Fabric created the room with encryption in `initial_state`, or joined it by an invitation whose state shows encryption, or turned its encryption on (any `sync.setState` of `m.room.encryption`: Room Settings' Turn On, an agent's change) | expected encrypted from the transaction that queues the creation, records the invitation or queues the change, with the people invited: no snapshot, gap fill, state reset or 404 writes `unencrypted` for such a room, and its state counts as complete only with the encryption event and a member event for every invited person | expected encrypted from the transaction that queues the change, as from `unknown` | |

(Until 2026-11-15 the last row read "`encrypted` once observed in sync, never
assumed before". A sync answered between the creator's join and the
encryption event then wrote `unencrypted` from a partial state, and the first
message queued at creation went out in clear.)

Turning encryption on holds the room from the press, for every kind of event
this account sends into it (messages, files, reactions, call signalling on the
call's own lane, verification): whether or not the server has the change or
has echoed it, a send waits for the room's encryption event or is encrypted,
and the last check refuses clear bytes for it. The change's own ten-second
wait for its echo, and its read-back, decide only that the change was made,
never that the room may get plaintext. The change runs at once, on no lane,
never behind the room's messages or its other settings: what was queued
before the press waits for it and goes encrypted once it has landed, and a
message whose file went up before the press uploads its file again,
encrypted, so its event names only the encrypted copy (until 2026-11-17 the
change waited on the room's lane behind such a message, which waited for the
change; `EncryptionChangeNotBehindSendsTests`). A file uploaded before the
press cannot be taken back: it reached the server unencrypted while the room
was, and stays there, named by no event once the message goes encrypted. A
change the server refuses for want of the right (`M_FORBIDDEN`) ends the hold,
and the room's messages go as they would have, unencrypted; a person the
room's rules already deny is told at the press and nothing is queued. A change that fails otherwise leaves the room
held: nothing goes in clear, and Room Settings and the conversation (the bar
in the composer's place) say "Couldn't turn on encryption." with Try Again and
Keep Unencrypted (`FailedEncryptionChange`, which finds the
failed change on its own queue, not the room's lane). Try Again sends the change again,
the room still held. Keep Unencrypted, in one transaction, withdraws the failed
change, releases the hold (the `turnedOnHere` row goes; a room expected
encrypted for another reason keeps its row), and ends every send of the room
still on its way, of which nothing has left this Mac, not sent as
`keptUnencrypted`, as it does one that already ended because the hold outlasted
its wait; a message whose file went up before the press keeps that upload and,
sent, names it, nothing uploaded twice. Such an item goes only through its own Send…, which asks first "Send
without encryption?"; it keeps its place in the room's queue, so what is
written afterwards follows it, as it follows any message not sent (C54), and
its row says it waits behind a message not sent (`OutgoingQueueState.behindNotSent`), never "Sending…". The
reason is stored in the sync store's `outgoing.failure` (sync 17). A
message that ended not sent while the room was held (its wait ran out, or
the last check refused it in clear) is kept unencrypted the same way, and a
message kept unencrypted goes only with the consent its Send… gives
(`RetryOutgoingCommand.unencrypted`): a Try Again or Send Now from a row
drawn before then sends nothing. Delete on a Turn On held for want of a
connection does exactly what Keep Unencrypted does
(`FailedEncryptionChange.dropHeldChange`; the lead's decision of
2026-11-17, `HeldTurnOnDropTests`): no message typed in the belief that it
would be encrypted leaves in clear without its person pressing something
that says so. (Until 2026-11-16 nothing
marked the room before the echo: a call's invite went out in clear at once,
and a message after an echo slower than ten seconds; `EncryptionTurnedOnHereTests`,
`EncryptionTurnedOnRigTests`, `EncryptionTurnedOnCapabilityTests`).

A send never chooses plaintext unless the state is `unencrypted`; `unknown`
makes the send intent fetch the state event first (C86). A send into a room
expected encrypted waits for that complete state, asks the state endpoint
once, and ends "not sent" at its normal bound; it is never planned in clear.
The last check before a room event or a plain upload reaches the network
refuses cleartext for a room that is encrypted, expected encrypted, or whose
store cannot be read; redactions stay clear, as servers must read them. A
refused send is planned again from its prerequisites when the room changed
after its bytes were made; when its decision still says clear, the decision
and the check disagree, and the refusal is final for that attempt: the item
ends not sent, "This conversation is encrypted and the message could not be
encrypted.", with Try Again (`couldNotEncrypt`), never planned again by itself
(until 2026-11-17 it went back to its prerequisites without end;
`SendRefusalBoundTests`). The decision itself
is EI's single function (`EncryptionService`), fed by `RoomFactsSource`.

Nothing this account sends into an encrypted room is readable by the server
except the Megolm envelope (`algorithm`, `ciphertext`, `session_id`, and the
deprecated `sender_key` and `device_id`) and these named exceptions, which the
Matrix specification requires (the lead's decisions D1 and D2, 2026-11-15,
and of 2026-11-16):

1. A reaction, whole, in its bare form only (its content exactly
   `m.relates_to` with `rel_type` `m.annotation`, an `event_id` and a `key`;
   `EncryptionDecision.isBareAnnotation`, read by the decision and by the
   last check where the bytes leave; any other `m.reaction` is encrypted like
   a message), and only where a message would be encrypted: a room whose
   state is unknown makes it wait, and one with an algorithm Fabric does not
   implement refuses it, as a message.
   Its relation, with the emoji as the annotation's `key`, stays outside the
   ciphertext of any encrypted event ("Forming relationships between
   events": the server groups reactions, edits and threads by it), so the
   server and its operator see who reacted to which message with which
   emoji however it is sent; encrypting it hid only its type. And encrypting
   it cost what other people see (the owner's report R19, 2026-11-17): the
   default push rule `.m.rule.encrypted` notifies every member for an
   encrypted event, where `.m.rule.reaction` silences `m.reaction`; and a
   reaction taken back left a redacted `m.room.encrypted`, which other
   clients draw as a deleted message. Other clients send reactions in clear
   for these reasons. Until 2026-11-17 Fabric encrypted them; an encrypted
   reaction is still read (`ReactionInTheClearCapabilityTests`,
   `NothingInClearWireTests`, `EncryptionValuesTests`). A reaction an older
   build sent encrypted cannot be changed: taking it back still redacts that
   `m.room.encrypted` event, which other clients go on drawing as a deleted
   message (`OlderEncryptedReactionTests`).
2. The target of an edit, a reply or a thread message, for the same reason:
   its relation shows only its kind and the event it points at (`rel_type`,
   `event_id`, `is_falling_back`, `m.in_reply_to.event_id`), never its words.
3. A removal and its reason. `m.room.redaction` is never encrypted: the server
   must read `redacts` to remove the event's content, and the optional
   `reason` travels in the same body (`redaction.yaml`). Wherever a removal
   offers a reason field in an encrypted room, the line under the field says
   so: "The reason is not encrypted. The server and everyone in the
   conversation can read it." (Delete Message has no reason field today, so
   it carries no line; DESIGN.md keeps the sentence in Remove…'s spec.)
4. State events. The specification encrypts only message events: the server
   resolves a room's state, checks every event against it and serves it to
   people who join, so a conversation's name, topic and picture
   (`m.room.name`, `m.room.topic`, `m.room.avatar`), its pinned list
   (`m.room.pinned_events`) and every other state event reach it in clear. In
   an encrypted conversation Room Settings carries one line: "A
   conversation's name, topic and picture are not encrypted."
5. The reasons given when removing or banning someone. They travel in the
   person's `m.room.member` state event (`reason`), which the server must read
   to apply the membership. The reason fields of Remove and Ban carry "The
   reason is not encrypted." in an encrypted conversation.

The wire tests read every event the server stores from this account against
this list (`ClearEnvelope`): `NothingInClearWireTests` on tuwunel,
`NothingInClearRigTests` on the in-memory server.

### 9.5 DMs

| Element | Rule |
|---------|------|
| Parsing `m.direct` | Per entry into `direct_entry`, keeping invalid keys and values verbatim (C22, M5). |
| Directness | A room is direct when a valid entry lists it, or when the user's own invite carried `is_direct: true` and no `m.direct` entry for it exists yet. Accepting such an invite keeps it direct: the transition into `joined` (the join intent's recording, or the stream's join when it comes first or another client accepted) queues `sharedDocumentEdit(m.direct, add(inviter, room))`, read before the join deletes the invite (`AcceptedDirectInvites`, CR-W7-13; spec "Direct Messaging": the invitee's client records the room too). A guest may not write `m.direct`, so it records a held acceptance (`direct_held`) instead, which counts as an entry until the upgrade publishes it (9.10). |
| `openDM(user)` | One function: find a joined or invited room flagged direct whose other members (joined or invited) are exactly `user`, preferring the most recently active (`DirectRooms.existing(with:account:presence:in:)`: `.joinedOrInvited` opens a chat, `.joined` finds one to send into, CR-W7-9). A room whose member list is partial (6.7) and whose stored members name nobody besides `user` also qualifies when the server's summary names `user` as its one hero and counts two joined and invited members, since a lazy-loading server sends no member event of a user who sent nothing in the batch (BB CR-W13-3); else intent `sync.openDM`: `createRoom` with `is_direct: true`, `invite: [user]`, `preset: trusted_private_chat`, `initial_state: [m.room.encryption]` and the idempotency key (backbone 4.5), then a `sharedDocumentEdit(m.direct, add(user, room))` with a `mustAttemptFirst` dependency on the creation. Neither creation applies the own join locally: the settle step queues the `m.direct` edit and then waits as an observation until sync places the join, and the handle resolves only then (CR-W7-7). |
| Drafts before the room exists | Kept in `ui.sqlite` keyed by `DraftTarget.user(UserId)` and moved to `.room(RoomId)` when the creation is observed (M6). |
| First message | A send queued into the pending DM depends (`mustSucceedFirst`) on the creation intent and then waits for the prerequisites of 12.4 (own join observed, encryption observed, invitee member and device list known), so it is never encrypted for only the sender (C35, C50). |
| Verification request | EI's in-room request to a user (EI 1.24) goes to the chat `openDM`'s lookup finds among the chats the user has joined (`presence: .joined`: a chat the user is only invited to, say one the peer invited them back to after they left, would hold the send at its own-join prerequisite forever); with none, `VerificationRoomSends` creates a `sync.openDM` intent whose purpose `verificationRequest(to:content:)` carries the request content, and its settle step, once the room exists, queues the `m.direct` edit and the request's send on the room's verification lane. The send waits for the prerequisites of 12.4 like any first message, so the request goes only into a chat confirmed in room state (element-web#23819). A creation for a verification that fails for good is EI's internal work with no echo or form, so `OpenDMKind.failing` hands it to EI (`recordUnsentInRoomRequest(to:chat:reason:)`, `.notCreated` before the room exists) and the user who asked sees a failed flow instead of waiting (CR-W7-10). |

### 9.6 Spaces

`SpaceGraph` (crossRoom) maintains `space_edge` and `space_closure`:

| Rule | Detail |
|------|--------|
| Child edges | From `m.space.child` state in joined spaces with a non-empty `via` (spec spaces). A redacted or empty-content child event removes the edge (rooms M7). |
| Parent edges | `m.space.parent` with `canonical`: kept as `parentClaim`; promoted to `parentCanonical` when the sender's power level in the parent (known only if Fabric is in the parent) allows `m.space.child`. Claims never move a space under another space in Fabric's display unless canonical (element-meta#306). |
| Ordering | Spec order: valid `order` strings (printable ASCII 0x20-0x7E, at most 50 characters) by byte comparison first, then children without `order`, then `edge_ts` (the `m.space.child` event's `origin_server_ts`, spec-mandated), then room ID; a total order, property-tested (rooms M7) over the product of its fields' boundary values, every pair of the sorted 186 children checked: no `order` or orders of one and two characters from `a`, `A`, `b`, `~` and space, `edge_ts` 0 and 1, three room IDs (20.4, CR-W13-58). |
| Closure | Incremental: an edge change recomputes descendants of the affected spaces by breadth-first walk with a visited set (cycle-safe), bounded by the space's size; depth capped at 16. |
| Unjoined intermediates | `GET /rooms/{roomId}/hierarchy` pages are stored in `space_hierarchy_cache` with `fetched_commit`; a stale page (older than 10,000 commits) is refetched when the space is opened; `M_INVALID_PARAM` on a `from` token restarts pagination from the first page (rooms M7). |
| Placing rooms | `SpacePlacement` (`Sources/FabricSync/Rooms/Admin/`) is the one headless entry point for adding a room to a space and taking it out (CR-W12-90): the space's `m.space.child` and, where the account may send it in the room, the room's `m.space.parent`, canonical only when the store knows no other canonical parent of the room; each `via` names the own server, then the room's joined members' servers by member count, at most three. It refuses before queueing a space in itself, a room that already contains the space among its known descendants (`SpaceChildren.descendants`), a target that is not a space and an account below the space's `m.space.child` level, and says when the parent half was not written. Both edits are shared-document edits (13.3). New Room refuses a room inside a space the account may not add rooms to (`refusalOfNewChild`), creates the room with the canonical `m.space.parent` in `initial_state`, and its creation intent queues the space's `m.space.child` once the room exists (12.1, CR-W12-98). |
| Space explorer | The explorer lists a `/hierarchy` walk depth-first from the space, each parent's children by this table's Ordering from its `children_state`, each room once at its first place (a page leaves out what an earlier page listed), rooms no listed edge reaches after them; a join carries the `via` of the edge that listed the room, else the stored `m.space.child` of the explored space (CR-W12-91). |

### 9.7 Power levels and capabilities

```swift
/// What a user may do in a room: a pure function of current state, memoised by the state rows' versions (rooms M9).
package init(user: UserId, powerReading: RoomPowerReading,          // .known(RoomPowerFacts(rules:creators:levels:)) or .unknown
             membership: CapabilityMembership, encryption: CapabilityEncryption)   // RoomCapabilities
package func capabilities(of room: RoomId, in txn: borrowing T, memo: RoomPowerMemo) throws(StoreFailure) -> RoomCapabilities   // RoomFacts
```

Room-version rules decide string-integer tolerance (v1-v9), integer-only
(v10+), and creator privilege above all integers (v12, `additional_creators`).
Edits to power levels go through the shared-document editor (13), so a
concurrent change by another admin is preserved (M9).

`RoomCapabilities` (`Sources/FabricSync/Rooms/State/RoomCapabilities.swift`,
with `PowerLevelChangeRules.swift`; CR-W2-14) mirrors `rooms/v12.md` auth
rules 4 to 10, `redaction.yaml` and `m.room.power_levels`. Its questions are
`send(_:)`, `sendState(_:stateKey:)`, `invite(_:)`, `kick(_:)`, `ban(_:)`,
`unban(_:)`, `redact(.own | .others)`, `powerLevelChange(to:)`,
`assignableLevels(for:)`, `power(of:)` and `role(of:)` (Creator, Admin at
100, Moderator at 50, Member). Each answers a tri-state verdict:

| Verdict | When |
|---------|------|
| `allowed` | every rule the action passes holds |
| `denied(reason)` | the first rule that refuses, in rule order: the account's own membership is not `join` (rules 4.2, 5.2, 6.1 and 6), a level it does not reach (`belowLevel` with the field and level), a target not strictly below it, an invite of a joined or banned user, another user's state key (rule 9), or the part of rule 10 a power-level change breaks |
| `unknown(missing)` | no rule refuses but an input has not arrived: the create event or the power levels (a room whose state is partial, stale or still arriving in parts; an invalid power-levels event, such as string levels in v10 or later, or a create event of an unknown version), the own membership, a target's membership, or the room's encryption when the two readings of a send differ |

An unknown answer never denies, and a surface never hides an action only
because an answer is unknown; the server stays authoritative. The one
exception is Delete on an own event (R078): the timeline row offers it only
when `redact(.own)` is known `allowed` (`RowRoomCapabilities.allows` in
`Sources/FabricUI/Accessibility/TimelineRowDescription.swift`), so it is
left out while the shown room's rules are not read
(`RowRoomCapabilities.notRead`) and while `redact(.own)` is unknown. A
removal cannot be taken back, so it waits the moment it takes the room's
state to arrive rather than being offered to an account the server may
refuse. Sends read the type on the wire: in an
encrypted room every message event except `m.room.redaction` goes out as
`m.room.encrypted` (EI 1.17), so `send(_:)` reads that type's level; while
the encryption is unknown an answer on which both readings agree follows
them and one where they differ is unknown. Redactions keep their own type.
Rule 10.6 compares a top-level level's presence as well as its value
(`RoomPowerLevels.stated`), rule 10.9 the listed `users` entry. A complete
state with no power levels reads the version's defaults.
`RoomFacts.capabilities(of:in:)` reads the version, `m.room.create` (its
sender and `additional_creators`), `m.room.power_levels`, the own
membership and the encryption state; `RoomPowerMemo` reuses the parsed
power inputs while the create and power-levels rows are byte for byte the
ones it parsed (a redaction or revalidation changes them).
`RoomPermissions` (`Sources/FabricSync/Rooms/Admin/`, CR-W12-94) is the
headless facade Room Settings' Permissions section and the member menu's
Role edit through: it reads the version rules, creators and levels with
the account's own power and grant ceiling (its own level; the room's largest
integer, 2^53 - 1, for a version 12 creator), and hands out one
`SharedDocumentEdit.powerLevels` per change, refusing before queueing a
grant above the ceiling, any level for a version 12 creator, and every
change rule 10 refuses (a member at or above the account's power, an action
whose current or new level is above it).
`RoomCapabilitiesModel` (`Sources/FabricPresentation/RoomCapabilities/`) is
the live per-room read over `roomState` and `membership`, publishing only a
changed value; `TimelineModel.roomCapabilities` holds it for the shown room,
and every wave-14 surface reads its gates there.

### 9.8 Room upgrades

`room_summary.predecessor_nid`/`successor_nid` come from `m.room.create`
`predecessor` and a valid `m.room.tombstone`. `RoomListOrder` shows one entry
per chain: the newest joined room; a tombstoned room whose successor is not
joined shows a "join the new room" action using `via = [server of the
tombstone sender]`. Loops (A tombstones to B, B to A) are detected by a
visited set and break at the room with the higher room ID. On observing the
user's join of a successor, intent `sync.migrateRoomSettings` copies tags
(room account data `m.tag`), room-specific push rules (`override`/`room` rules
for the old room ID, through 13) and the `m.direct` entry. Unread counts of a
predecessor with unread activity fold into the successor's row until the
predecessor is read (rooms M8, unread U11).

Both directions are read from the room's current state, not the summary rows
(`RoomUpgradeLinks.read`, CR-W14-43): the successor is the valid tombstone's
`replacement_room` with the tombstone's sender, body and event ID; the
predecessor is `m.room.create`'s `predecessor.room_id` with the create
event's sender; a link naming the room itself, or a tombstone whose
`replacement_room` is not a room ID, gives none. Each carries
`via = [server of its sender]` (`room_upgrades.md`: "clients SHOULD parse
the event `sender` and use the resulting server name as a `via`
parameter") and the account's membership of the other room. The
predecessor opens at `predecessor.event_id` when the create event names it;
otherwise at the old room's `m.room.tombstone` when the store holds the old
room's state (`m.room.create`: "If not set, clients SHOULD search for the
`m.room.tombstone` state event to navigate to"); failing both, at the old
room's live end. A room the user is joined to opens with no request, also an
old room `RoomListOrder` hides behind its joined successor.
FabricAppRole's `RoomUpgradeNavigation` (on the account surface) runs
`goToSuccessor` (the join of `SuccessorJoinCommands` on the successor's
lane, then its migration) and `goToPredecessor` (a `sync.membership` join
with the create sender's server, sent only because the user asked), each
followed until the store records the join or the server refuses it; both
joins go through the shared membership path, so 12.1's `server_name` or
`via` rule applies to them. Go to New Room's gate is `SuccessorGate`
(`RoomUpgradeNavigation.offer(for:access:)`, DESIGN [C60]): no valid
successor gives nothing; a joined successor opens; a full account's offer
follows the successor's summary (`DirectoryReader.summary(of:via:)` with
the tombstone sender's server, under its summary gate) through the join
conditions (the room-version row against `m.room_versions`, then the join
rule under the advertised versions and the version's feature matrix); a
guest's follows the successor's `m.room.guest_access` from a state read
(`DirectoryReader.guestAccess(of:)`); anything not known offers the join.
The summary keeps no omitted `allowed_room_ids` apart from an empty one, so
an empty list there reads as not known.

Upgrading (`POST /rooms/{roomId}/upgrade`, CR-W14-43) goes through
`RoomUpgradePlan`, read with the stored capabilities: `RoomVersionAdvice`
judges the room's version against `m.room_versions` (a version not labelled
`stable` is unstable; a server without the capability, or without
`/capabilities`, offers version `"1"` as the default and only stable
version), recommends an upgrade when the version is unstable and the
server's default differs, and suggests it only to a user who may send the
room's `m.room.tombstone`. The plan proposes the server's default, carries
the room's creators other than the upgrader as `additional_creators` when
the room's version has them (12 on) and the target may (a known version
with the feature, or one this build does not know, which a server ignores
the field for when it lacks it), lets the caller choose them instead, and
refuses before queueing a target the server does not list, the room's own
version or a known older one, and a user below the tombstone's level.
FabricAppRole's `RoomUpgrader` (`RoomAdminBackends.upgrader`) submits the
plan's `sync.roomAdmin` upgrade and answers with the replacement room.

### 9.9 Other room features

| Feature | Design |
|---------|--------|
| Ignored users | `ignored_user` from `m.ignored_user_list`; timelines hide their events at read time (no rows change): every main, cursor, around and thread window statement (DC's `TimelineWindows` and presentation's in-snapshot copies) leaves out events whose sender is in `ignored_user`, so a window holds the requested number of shown rows and its live edge is judged by the newest row it may show; reaction groups subtract the distinct ignored senders among their counted annotations at read time (a group left with no sender and no own reaction is not shown; its display key comes from a shown sender), so the stored aggregates never change. Thread summaries do the same (`RelationsRead.threadSummary`, CR-W12-78): the count loses the ignored senders' replies, the latest reply and activity commit are the newest shown reply's by the summary formula's own order, a thread with no shown reply reads `noReplies`, and the server's bundled `m.thread.count`, which already leaves ignored users out, is compared with the shown count; poll tallies leave out ignored voters (8.10), and the thread list hides roots ignored users sent and orders by the shown activity (8.5). Invites from them are hidden. A change of a user's ignored state marks `accountData` at the account and at the rooms that user invited the account to, shares a DM with, or is joined to in a joined room (an open timeline of that room reads again; ES's timeline query takes `accountData` at its own room only); at an invite that mark is what makes `RoomListOrder`, which takes `accountData`, hide or show it in the same commit, and the live room list reads again on the entry's `roomListOrder` mark. No `membership` is marked: no membership changed. The room-list preview leaves their messages out too (10.3): the same write also marks the joined rooms where the user holds any membership, the rooms whose preview is the user's event (what an ignore takes away) and the rooms where the user has a placed main-sequence event newer than the preview, or any when the room has none (what an unignore brings back, whether or not the store holds the user's member event), and finds those rooms' latest event again in its commit. Unignoring queues `sync.refreshRoomState` (idempotent per room) only for the joined rooms the user is joined to, not a global resync (ignore_users.md, STARTUP-05). The list is read for display by `IgnoredUsersReading` (sorted by user ID) and written by Block and Unblock (`IgnoredUsersBackend`, 13.3; CR-W12-83). |
| Room previews | `GET /room_summary/{roomIdOrAlias}`, and for world-readable rooms `GET /rooms/{roomId}/initialSync` / `GET /events?room_id=` (peeking): idempotent reads whose results the view model holds in memory; nothing is written to the account store, so a preview never creates membership-epoch confusion. While a peek is shown, `RoomPreviewModel` follows the room as `room_previews.md` asks ("initialSync, followed by GET /events"): it long-polls `RoomPreviewing.peekNext` (`DirectoryReader.peekNext`, 30 s server wait) from the previous answer's `end`, appends what arrives, polls an empty answer without `end` again from the same token, ends at an answer that carried events without one or at a refusal, retries other failures after 2, 5, 15, 30 and then 60 s keeping the shown events, and stops on `close()` or a newer `open` (the poll in flight is cancelled; CR-W12-69). A peek read through `/messages` has no `end` and stays a snapshot. What a user without a deciding membership can do is `DirectoryJoinAction` (FabricPresentation), the one join-rule rule the directory shares: no rule and `public` join, `restricted` joins through its allowed rooms, `knock_restricted` offers the restricted join or the knock with the allowed rooms kept (`RoomPreviewAction.joinRestrictedOrKnock`), `knock` knocks, and `invite`, `private` or an unknown rule need an invitation. The summary follows the server (DESIGN 3.15's gate, CR-W14-35): `DirectoryReader.summary(of:via:)` sends `GetRoomSummary` when `/versions` advertises v1.15 or later, MSC3266's `GetRoomSummaryUnstable` (`GET /_matrix/client/unstable/im.nheko.summary/summary/{roomIdOrAlias}`, the stable `via` and response, a prefixed `im.nheko.summary.room_version` read too) when it lists only `im.nheko.summary` in `unstable_features`, and nothing otherwise, which reads as the `M_UNRECOGNIZED` 404 a server gives for an endpoint it does not serve. The versions come from the account's stored server facts (`DirectoryVersions.recorded`), or from `/versions` while those are unknown. The app's `AccountSurface.makeRoomPreview()` composes the production `RoomPreviewModel` over the account's reader. |
| Server notices | `m.server_notice` messages in rooms tagged `m.server_notice` render in their own section. `ServerNoticeRoom` (`tagged`, `untagged`, read from the room's stored `m.tag`) is the one predicate: outside the tagged room the msgtype must be ignored (server_notices.md), so counts leave it uncounted (11.2), PN's ledger records it `suppressed(.serverNoticeOutsideNoticeRoom)`, the timeline and the thread surfaces hide it, the room-list preview never takes it as the latest event (10.3), and an edit into one is ignored (CR-W7-14, CR-W7-15). The rule's two facts (the tag, the msgtype) live in FabricProtocol's `ServerNoticeRule`, which FabricSearch reads too: the index keeps a notice's text and records its kind, and the query hides it outside the tagged room (14.2, CR-W6-15). Active notices are the pinned `m.server_notice` messages of the joined tagged room (9.11, `ActiveServerNoticesReading`, CR-W3-18). |
| Aliases, directory | `PUT/DELETE /directory/room/{alias}`, `GET /rooms/{roomId}/aliases`, visibility endpoints: `userVisible` intents; `GET /publicRooms`/`POST /publicRooms`: idempotent reads. Alias joins resolve to a room ID first and reuse an existing record (M4). A directory row keeps the chunk's `join_rule` (absent is `public`), since the directory lists rooms by visibility and a published room may be one to knock on or one that needs an invitation (`_index.md` "Room directory"); joining from it follows `DirectoryJoinAction`: a `sync.membership` join, a knock (`.knock(via:)` with the user's message as `StatedReason`, `POST /knock/{roomId}`, watched until the store shows `knock`), or no request for a room that needs an invitation. A `knock_restricted` room is joined first (its `restricted` rule); a join the server refuses with `M_FORBIDDEN` answers with the knock offered, and the knock then imported dismisses the failed join from the room's lane (CR-W12-47 (4); CR-W12-69). |
| Bulk membership | "Leave space and its rooms" creates one membership intent per room in the room's lane plus a `BulkOperation` row listing them; DMs are excluded unless selected; progress and the final per-item report come from the intents' states (M11). |
| Report content | `POST /rooms/{roomId}/report[/{eventId}]`, `POST /users/{userId}/report`: `userVisible` intents. |
| Jump to date | `PaginationDemand.focusDate(room, instant, direction)`: `GET /rooms/{roomId}/timestamp_to_event` with `ts` and `dir` (`f` or `b`), then the focused-view path (7.5) for the event it names, placed as it is (`ContextLoader.place`): an edit it names is not resolved to its original, which may lie on the other side of the instant. `M_NOT_FOUND` is the typed `noEventInDirection`, never a generic failure. The event named may be one the timeline does not draw (`room_event_by_timestamp.yaml`), so the jump centres the nearest message from it in the asked direction: an event without a `state_key` that renders as its own row of `main` (`PageVisibility`, not in a thread, not an ignored sender's); state changes are never the centre, and a window around the message shows them beside it. The controller scans the placed sequence that way; when the scan reaches a gap first it pages into it (one page per step, `.pagination(trace, .focus)`) within the demand's budget of 10 requests, and when the budget is spent it centres the server's event (`nothingShownNearby`). A message more than 24 hours (`DateFocus.rangeBound`) from the instant is returned `outsideRange(closest:)`. Two jumps in flight whose servers' answers name one event share that event's one `/context` (7.5's single flight). `TimelineModel.focus(at:direction:)` asks for the start of the chosen day in the formatter's calendar and focuses the message like `focus(on:)` (`nothingShownNearby` focuses the server's event and counts as landed); its `DateJump` state is the sheet's (W14.5). A newer jump supersedes an older one: the older's answer and its wait for the owner are dropped. An answer that another process owns the account shows `waitingForOwner` and is asked again once this process owns it (ES 1.3.7). Offered only where `AccountCapabilities.availability(of: .jumpToDate)` is `.offered` and the server advertises v1.6 (`org.matrix.msc3030` alone does not count), so a guest never sends the request (CR-W5-16). |
| Mutual rooms | `GET /mutual_rooms` paged read (`from` set to the previous page's `next_batch` with the same `user_id`), sent only to a server advertising v1.19 and only for an account whose capabilities offer it (ES 1.4.7), merged with local `room_member` knowledge (CR-W12-79). The store's rooms are listed first, in its order, and every row shown keeps its place: a store room the server also lists is marked as known to both where it stands, and the server's other rooms follow in its order. A server without v1.19 is sent nothing and the store's list stays alone; one that refuses (`M_UNRECOGNIZED`, 404, an expired `from`) or cannot answer leaves the store's list with the server's part marked unavailable. The shown count is the larger of the server's `count` and the rows shown while pages remain, and the rows shown once the list is complete or the server is out of the picture. While some joined room's member list is partial (9.3) the store's list may miss a shared room, which the model says (`MutualLocalCoverage.partial`), so the store's list alone carries DESIGN 3.13.11's caption; the model also keeps the grouped order (both, store only, server only) for the next opening. |
| Join rules | `RoomFacts.joinAccess(of:in:)` reads `m.room.join_rules` whole into `RoomJoinAccess` (CR-W12-89): the rule (`invite`, `public`, `knock`, `restricted` and `knock_restricted` with their `m.room_membership` rooms, any other name as written, never collapsed to `invite`; a room without the event is invite-only), the `allow` entries of other types and the event's other members kept verbatim, and the room's version. `JoinRuleKind.offered(in:)` lists what a version has (knock 7, restricted 8, knock_restricted 10; only invite and public for a version Fabric does not know), and `RoomJoinAccess.command(setting:in:)` writes the whole content (restricted rules with `allow`, every other rule without), refusing before queueing a rule the version lacks unless it is the rule in effect (`JoinRuleRefusal.notSupportedByVersion`). |
| Room creation | New Room's `createRoom` request (`RoomCreationRequests`, FabricAppRole; CR-W12-89): a space gets `creation_content.type` `m.space` and `power_level_content_override` `{"events_default": 100}` (`spaces.md`); a room for a space's members gets `m.room.join_rules` `restricted` with the space in `allow` in `initial_state`; a room created in a space gets the canonical `m.space.parent` there, and `CreateRoomCommand.place` hands the space to the creation intent (purpose `inSpace`), whose `settle` step queues the space's `m.space.child` for the room in the transaction that records it, through the own server (9.6, 13.3; CR-W12-98), so neither a quit nor a form that stopped waiting loses the placement; co-creators go in `additional_creators`. A room needing `restricted` or additional creators is created in the server's default version when that has them, else in the newest stable version `m.room_versions` lists with them (`RoomCreationVersions`; no capability means version 1 only, unread capabilities offer nothing beyond a plain room), and is refused before queueing when none has them. |
| Third-party invites | `POST /rooms/{roomId}/invite` with `id_server`/`medium`: membership intent; `m.room.third_party_invite` state parsed (third_party_invites.md) and shown as a timeline line by its `display_name`, an emptied one as the revocation named from the previous content, and an `m.room.member` invite carrying `third_party_invite` as the binding of that invitation (CR-W14-40). The room's accepted invitation tokens (CR-W6-20): every `m.room.member` event the store receives for a room, from any path (sync state and timeline, state parts, `/members`, `/state`, scrollback, `/context`, fetches by ID), adds its `third_party_invite.signed.token` and the one of its `unsigned.prev_content` to `accepted_invite_token` in the transaction that ingests it; a token is never removed while the room is kept, and the forgotten room's deletion drops the room's set (16). `RoomThirdPartyInvites` reads the room's `m.room.third_party_invite` keys beside the set in one snapshot: an invitation is pending while its content names the invitee (`display_name`) and its state key is not in the set, so 3.13's Invited group stops listing it once it is accepted or declined, even when the deciding member event was seen only as a later event's previous content. |
| Addresses and directory listing | `RoomAddresses` reads `m.room.canonical_alias` (main and alternatives) and refuses locally text that is not a `RoomAlias`; the room settings backend (`RoomSettingsAdmin`, FabricAppRole) lists the server's local aliases, publishes and removes aliases (`sync.roomAdmin` `publishAlias`, `removeAlias`; removing the main address records its clearing from `m.room.canonical_alias` first and the removal only once that is recorded, and while the room's addresses cannot be read (an unreadable store, or state that does not show the event yet) a removal records nothing and answers `.failed(.storage)`, since whether the alias is the main address is not known; the two run on their own lanes, so the server may take either first and a clearing that fails later does not hold the removal back: the change's follow reports that failure, and a server that does not drop a deleted alias from the event itself leaves the room naming it), edits the canonical alias (13.3) after resolving each newly named alias, and reads and sets directory visibility. A server's `M_BAD_ALIAS` ends the command as `RoomAdminFailure.connection(.refused(.badAlias))` (CR-W12-95). |
| Server ACL | `ServerACLDisplay.read` reads a mistyped ACL with the schema's defaults (6.6); `ServerACLEditing` and the room settings backend edit it within the account's own server (13.3; CR-W12-96). |
| Policy server | `RoomPolicyServer` reads `m.room.policy`: none (no event, emptied or unreadable) or the named server with its key, in use only while a user of that server has joined (`m.room.policy.yaml`). The room settings backend offers Set… and Remove only on a server advertising v1.18 and to an account with the power to send the event (read-only otherwise; owner decision 2): Set… looks the key up and refuses a server none of whose users has joined, Remove writes empty content at once as one durable `sync.setState` (CR-W12-97). |
| Third-party networks | `/thirdparty/*` reads for the directory (CR-W12-92). `PublicRoomsQuery.network` (`matrixOnly`, `allNetworks`, `instance(id)`) scopes a listing; any network but `matrixOnly` uses the filtered `POST /publicRooms` with `include_all_networks` or `third_party_instance_id`, and `next(after:)` keeps the network with the page's token. A by-protocol or reverse lookup the server answers 404 is an empty answer. `BridgedNetworksModel` (FabricPresentation) lists protocols with their instances, browses an instance's rooms and checks each lookup field against the protocol's `location_fields` or `user_fields` and the whole `field_types` regular expression before any request; `RoomFormBackends.bridgedNetworks(for:)` offers it to members only (`thirdPartyLookup`, ES 1.4.7). |

### 9.10 Guest accounts (DC side)

A guest account (EI 1.36, owner decision 13) runs DC's whole pipeline: sync,
state, timeline, pagination, previews, the send pipeline, counts and the
ledger's inputs. Only the operations `guest_access.md` lists may carry its
token (EI S12), and FabricNet refuses every other one before sending (ES
1.3.7), so the guest profile composes DC's work so that nothing automatic ever
reaches that refusal. Every DC kind and command handler stays registered (EI
1.34); the profile picks variants at construction (`AccessProfile`, PN 1.3.7),
never by a check inside a running step.

| DC work | Member | Guest |
|---------|--------|-------|
| Filters (6.2) | inline, never uploaded | the same: `/user/{userId}/filter` is not listed |
| Rooms absent from a skeleton after a continuity loss (6.8) | reconciled to `left` after `GET /joined_rooms` confirms | each absent room's own member state is read (`GET /rooms/{roomId}/state/m.room.member/{userId}`, listed): `left` when the event's membership is not `join`, or when the server answers 403 or 404 (the guest is not in the room); a transient failure leaves the room joined for now and queues `sync.verifyOwnMembership` for it, as a failed `/joined_rooms` read does for each absent room of a member: the intent asks again at the `mustSucceed` pace until the server answers, and a 403, a 404 or a membership other than `join` leaves the room (a room left elsewhere sends no update that would settle it) |
| Join (12.1 `sync.membership`), the notification's Accept included | `POST /join/{roomIdOrAlias}` with `via` | `POST /rooms/{roomId}/join` (only that form is listed), which cannot carry `via` servers (EI S12); an alias is resolved first (`GET /directory/room/{roomAlias}`, which needs no token), and the servers it returns are dropped. So a guest joins a room on another server only when its own server can reach the room without help: it is already in it, the guest holds an invite, or the room ID names a server (room versions before 12); on tuwunel only the first, because it checks a guest's join against its own copy of the room's state (EI T6). The intent ends `rejected` as for a member. The code alone cannot say why (tuwunel answers `M_FORBIDDEN`, not `M_GUEST_ACCESS_FORBIDDEN`, and refuses a room its server is not yet in the same way, EI T6), so ES words a guest's failure from the code and from what the account knows of the room's guest access when the failure is shown: `can_join`; another value, or known state without the event; or unknown (ES 1.4.7). A guest's join answered 502 ends at once, as the permanent failure the engine records as `M_UNKNOWN`, instead of being retried as a member's 502 is: without `via` servers its server can only be saying it found no one to join through (tuwunel's "No server available to assist in joining."), which no retry changes (CR-W12-63). An invite's stripped state rarely carries `m.room.guest_access` (the spec's recommended list leaves it out), so accepting an invite usually joins while the guest access is unknown. The spec says the server MUST refuse the join without `can_join` even then, so a 403 leaves the invite row in place and the user can still decline it: importing a change of the user's own membership (a decline, a join tried again) dismisses the room's membership changes that failed for good, which would otherwise hold the room's lane (C54; CR-W12-47) |
| Leave | `POST /rooms/{roomId}/leave` | the same |
| Own membership ended by the server (9.1) | as 9.1 | as 9.1: a `leave` this device did not request (no own leave intent for the room) moves the room to `left`. ES words such a leave as the room no longer allowing guests only when its sender is the guest itself and the room's current `m.room.guest_access` is not `can_join` (ES 1.4.7): the module says the server MUST set the guests' membership to `leave` when the event stops allowing them, and a server does that in the guest's name (tuwunel's `users force-leave-room` and Synapse's guest kick both send it with the guest as sender). A leave another user sent is a removal, whatever the guest access, and keeps a member's removal line ("<name> removed you", with its reason). DC never sends a leave of its own on a guest-access change: the duty is the server's, and tuwunel, which leaves the guest joined (EI T6), keeps the room joined in Fabric too |
| Invite, kick, ban, unban (12.1 `sync.membership`) | `POST /rooms/{roomId}/invite`, `/kick`, `/ban`, `/unban` | `MembershipKind`'s guest variant sends `PUT /rooms/{roomId}/state/m.room.member/{userId}` (the listed state write, EI S12) with the target's new membership (`invite`, `leave` for a removal or an unban, `ban`) and the reason, as the room's power levels allow; the read-back and the echo are the member event's, as for a member. An invite has no `e2ee.shareHistory` dependency (a bundle needs an upload, EI 1.36). A server whose state write skips the federation invite delivers an invite to another server's user only when that server is in the room (EI T6); ES shows a guest who invites someone on another server a hint, not an error (ES 1.4.7) |
| Knock, forget, create room, open DM, room admin (aliases, directory visibility, upgrade), report | intents | not offered (ES 1.4.7); a command that arrives anyway ends `rejected(M_GUEST_ACCESS_FORBIDDEN)` at its request |
| Joining a tombstone's successor (`SuccessorJoinCommands`: `sync.membership` join with `sync.migrateRoomSettings`) | the join with the tombstone sender's server as `via`, then `MigrateRoomSettingsKind.copy` queues `sharedDocumentEdit` for tags, push rules and `m.direct` | offered as any guest join (a room upgrade copies `m.room.guest_access`): the join goes by room ID without `via` and fails worded as any guest join. A room upgrade also copies the join rule and invites no one (tuwunel's gives memberships only to its creator and sender, EI T6), so the successor of an invite-only room, a direct chat among them, admits the guest only once a member invites it there, as Element's upgrade of a private room offers to; "Join the new room" then joins with that invite and runs the migration below. The migration's guest variant composes no shared-document edit (a guest has no tags or push rules of its own, and its direct chats are held) and, in its transaction, copies every `direct_held` row of the predecessor to the successor with the same inviter, so the successor reads as direct and the upgrade publishes both rooms |
| Redaction (`sync.redact`) | `PUT /rooms/{roomId}/redact/{eventId}/{txnId}` | `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` with `redacts` in the content, on servers that advertise v1.18 or later (EI S13); not offered on older servers |
| Room events (`sync.sendRoomEvent`): text, reactions, edits, replies, polls, location, stickers from packs, call signalling | as 12 | the same kind; attachments and new pictures are not offered (upload is not listed, so a media step would end refused at its request), and the import records no `m.recent_emoji` edit |
| State (`sync.setState`, shared documents of kind `.state`) | as 12, 13 | the same, limited only by power levels; removing the room photo is an `m.room.avatar` write without `url` and needs no upload |
| Account data, room tags, push rules (`sync.sharedDocumentEdit` of every other key) | as 13 | not offered |
| Own receipts, the fully-read marker, the marked-unread flag (11.5) | import moves the outbox and the echo, and ensures `sync.publishMarker` | `MarkerImport` with publication `heldLocally`: the outbox and the echo move exactly as for a member, so counts drop, the ledger withdraws and the positions survive relaunch, but no publishing intent is created. A guest has exactly one device and nothing else can write its markers, so the held values stay coherent |
| Typing and explicit presence (12.1) | outboxes and intents | not offered; a guest's composer submits no typing and the import drops a typing command; `set_presence` on `/sync` stays (sync is listed): a `sync.setPresence` choice ("Show when I'm online", offered to a guest, ES 1.4.7) is kept in `presence_outbox` without a `sync.presence` intent, so the app's `/sync` carries it and no `PUT /presence` is sent; a choice that sets or clears a status message is refused whole and writes nothing (CR-W6-17) |
| Accepting a direct invite (9.5) | queues `sharedDocumentEdit(m.direct, add(inviter, room))` | records `direct_held(room_nid, inviter)` in the transaction that reads the invite; directness also counts a held acceptance, so the chat stays direct after its invite row is gone |
| Thread gaps (8.5) | `GET /relations/{root}/m.thread` | `/relations` and `/threads` are not listed, so `ThreadLoader`'s guest variant fills a thread gap in two steps, each page committed with the same token check as a `/relations` page. First, with no request: let O be the thread item on the gap's older side (the root when the gap is the thread's oldest item) and N the reply on its newer side. When both are placed in `main` and no gap item of `main` lies between them, `main` already holds every event of the span, so every stored reply of this thread placed in `main` between O and N and missing from `thread_item` is placed in the gap in `main`'s order, and the gap closes. This is the case where the room's own pagination already filled the span. Otherwise it asks `GET /rooms/{roomId}/messages?dir=b&from=<newer side>&to=<older side when known>&limit=100` with an inline filter that only lazy-loads members. Of each page it keeps the events that relate to this root by `m.thread` (`m.relates_to` is readable on encrypted events too): they are stored unplaced and placed exactly as a `/relations` page's replies are (`ThreadPlacement`), and decrypted through `FetchedEventSettlement`. The rest of the page is dropped, because `main` fetches its own events through its own gaps, and a page merged into `main` would need a merge site that a thread gap does not have (7.3). The gap closes when the page reaches a reply placed on its older side, or has no `end` (with `to` set the span is done; without it the room's start was reached). Otherwise `end` becomes its newer side. A page with no reply of the thread but a new `end` is progress, and a page whose `end` repeats the newer side is no progress, as for `/relations`. Bound: one demand sends at most the 10 requests of 7.4, so it reads at most 1,000 room events; a gap that survives the budget stays visible in the thread view, and the next demand on it continues from its moved newer side. The thread list shows the threads the store holds |
| Previews, peeking, the directory list, room summaries, profiles (9.9) | reads | the same: `roomInitialSync`, `peekEvents`, `/messages` and room state are listed and go with the token; `GET /publicRooms`, `room_summary` and profile reads go without it (ES 1.3.7). A server may refuse a token-less read (`M_MISSING_TOKEN`, 401 or 403): the read ends with that typed failure and no session damage, a summary falls back to the listed `GET /rooms/{roomId}/state` (which a world-readable room answers), and ES words the rest (ES 1.4.7). A default tuwunel refuses the token-less `GET /publicRooms` (EI T6), so a guest there has no directory list and joins by link, alias or preview |
| Jump to date, server search, user directory, mutual rooms, third-party lookups, space hierarchy, filtered directory search | reads | not offered |
| Server facts (ES 1.2.5) | versions, capabilities, media config, auth metadata | versions and auth metadata only (`/capabilities` and `/media/config` are not listed) |

Upgrade (EI 1.36 step 6). The member owner's first DC transaction after the
access change ensures `sync.publishMarker` for every `receipt_outbox` row
whose `desired_key` is ahead of its `sent_key` and for every room whose stored
`m.marked_unread` is true (a guest's server holds no such document), queues
`sharedDocumentEdit(m.direct, add(inviter, room))` for every `direct_held` row
and deletes those rows. Each publication goes through the normal kind, so the
newest value per key is sent once.

Upgrade onto another device (EI 1.36 step 3, `upgradedOnNewDevice`), or a
member sign-in of the guest's user (EI 1.9). The guest's store retires
`replacedAtUpgrade` in the compare-and-set that makes the new store's row
`active` (EI 1.8), so the account continues in a new store whose owners start
only after the guest store is retired, and the publication above cannot run
where the values are held. `sync.carryHeld` (a deferred job,
`DrainPolicy.appOnly`, registered in member owners beside
`e2ee.salvageRetired`) does it from the new store: it runs once the new
store's first skeleton has committed and opens read-only each retired store of
the user whose registry access is `guest`, whatever its retirement reason:
only a guest store holds such values, and a guest that its custody check
retired before its new device was finished, or that the upgrade's continuity
check retired, held them too. It reads them the way `e2ee.salvageRetired`
does (`RetiredStores`, the custody check's published key, `query_only`
connections, EI 1.11): a source whose key the Keychain cannot give now is
tried again later, and one that can never be read is recorded like a finished
one. It reads by room ID the held receipts and fully-read marker
(`receipt_outbox` rows ahead of `sent_key`), the rooms flagged marked-unread
and the `direct_held` rows. In one fenced transaction it applies them to the
rooms the new store holds as joined, exactly as the member's own commands
would: `MarkerImport` with publication (never backwards, so a position the
new device already moved past is kept), the marked-unread flag, and
`sharedDocumentEdit(m.direct, add(inviter, room))`, and records the retired
store's key in `carried_from`, so a kill repeats the job and a finished one
never runs again. A room the new store does not hold as joined is skipped. As
with salvage's `done` (EI 1.11), the job records a store in `carried_from`
only once that store's previous owner can no longer commit to it: a yielding
guest owner may still finish work in flight (PN 1.3.3), so until then what it
read is not final, and the job reads the store again (PLAN W12.4, build note
d). The debug crash point `carryHeld.afterRead` sits between a source's read
and the transaction that applies it, so the system tests kill the app inside
the job and see the next launch repeat it with one publication.

### 9.11 Pinned events and active server notices

`m.room.pinned_events` is read, never projected: `PinnedEventsReading` (FabricSync) reads a room's current list on
one snapshot, in the event's order (`m.room.pinned_events.yaml`: the order is guaranteed), a later copy of an entry
dropped. `PinnedEventsContent` keeps every entry that is an event ID and skips the others, so one malformed entry
never makes the whole list invalid state (6.6); a `pinned` that is not an array is still invalid. The shared-document
merge edits the raw list and keeps such entries (13.3).

Every entry is classified by `PinClassifier`, the one classifier the pinned list and the active notices share: the
stored event of the room, decrypted when encrypted (EI's stored results) and read through its winning edit.

| Entry | Standing |
|---|---|
| Stored ordinary message | `local` (sender, `origin_server_ts`) |
| Not stored | `unknown`; the caller fetches it by ID through the event loader (8.8), whose negative cache and retry instants decide whether a request goes out |
| Fetch remembered 404 or 403 (`event_fetch`) | `notDisplayable(.notVisible)`: the user may not see it |
| Redacted | `notDisplayable(.redacted)` |
| State event | `notDisplayable(.stateEvent)` |
| `m.server_notice` message in a room `ServerNoticeRoom` calls untagged | `notDisplayable(.ignoredServerNotice)` (9.9) |
| `m.server_notice` message in the tagged room | `activeNotice` (body, `server_notice_type`, `admin_contact`, `limit_type`); never among the ordinary pins (`RoomPins.ordinary`); one whose notice members do not decode is `notDisplayable(.malformedServerNotice)` |

`PinnedEventsReading.mayEditPins(as:in:snapshot:)` is 9.7's answer for the state event `m.room.pinned_events`
(effective power at least `requiredLevel(toSend:as: .state)`, joined), `unknown` while the levels are not loaded.

`ActiveServerNoticesReading` reads every joined room whose stored `m.tag` carries `m.server_notice`, in room-ID order,
and lists the `activeNotice` entries of each room's pins in pin order, with the notices rooms' `unknown` pins as
`missing`. Its `interest` is `roomState`, `accountData`, `membership`, `timeline`, `decryption`, `redactions` and
`relations` (pins, the tag, the membership, a fetch's commit, which marks `timeline` at the event, a decryption, a
redaction, an edit); `touches` holds for any mark of those kinds.

In the app the account's `AccountPins` (FabricAppRole, `AccountSurface.pins`) reads a room's pins, records Pin and
Unpin as `KeyedDocumentEdit(.pinnedEvents(room, .pin/.unpin))` commands on the edit's lane (the owner reads the latest
list, patches it and `PUT`s it), refuses an edit `mayEditPins` denies with its reason and sends nothing, and
`resolve` fetches the unknown pins by ID and reads the list again. The window's `AccountServerNotices`
(FabricPresentation; `AccountSession.serverNotices`, started after the first frame) follows the feed with that interest, reads again on
every concerning commit, and fetches the missing pins in the background (CR-W3-18).

---

## 10. Room list and summaries

### 10.1 `RoomSummary`

`RoomSummary` (perRoom) recomputes a room's `room_summary` row and the
affected `member_display` rows whenever any input of that room changes. One
row per known room; a room whose summary computation throws gets a row with
`health = degraded` and fallback values (C88, R5).

Its cost follows the change, never the room (Law 11, attack R1-P6). Member
names are maintained set-based: one read of the commit's member keys through
`room_state_by_commit` with their stored names, one read of every member
sharing an affected key (a changed member's old or new display name's look-alike
key, `DisplayNames.key`: invisible and directional characters removed, NFKC, then
ICU's UTS #39 confusable skeleton, so "Alice", "Alice" with a zero-width space and a
Cyrillic "Аlice" collide; hostile-input A8) through `room_member_by_fold`, and a
write per name that differs; a name is stored as drawn, with nothing invisible or
directional in it; a member whose row is gone loses its name in the same pass. The
member facts of the display name (counts and heroes) are read only when the
room has neither a name nor an alias (an invitation still reads them, because
an unnamed room's avatar is its only other member's), and reading them is
bounded: the joined plus invited count is `room_member_count`, which the
state writer moves with every `room_member` row that starts or stops being
joined or invited, and the heroes are an index-ordered read of
`room_member_by_membership` that stops after five members per membership
(10.2). `unnamedRoomMemberChangeProjectionWorkIsEqualInARoomTenTimesLarger`
asserts that one member's rename in an unnamed room costs the same projection
steps in both rooms. A repair rebuilds the room in chunks
(`ChunkedRoomRebuild`, 6.9): names a batch of members at a time in user order,
each counted against its look-alike key through `room_member_by_fold`,
then the row. `WriteTransaction.projectionSteps` counts the SQLite steps of a
transaction's projection pass; `snapshotChunkProjectionWorkIsEqualInARoomTenTimesLarger`
asserts that the same snapshot chunk costs the same in both rooms.

### 10.2 Display name

`RoomNaming.displayName(room)` (one function, used by list, header,
notifications, search, Spotlight) returns a structured value; presentation
and PN's notification builder localise it (backbone 8.6: no user-facing
formatting outside FabricPresentation and FabricUI):

```swift
/// A room's display name before localisation (10.2).
package enum RoomDisplayName: Sendable, Equatable {
    /// A non-empty `m.room.name`.
    case named(UserText)
    /// The canonical alias.
    case alias(RoomAlias)
    /// Up to five heroes' disambiguated names and the count of further members.
    case heroes([UserText], others: Int)
    /// No other members; names of members who left.
    case empty(formerMembers: [UserText])
    /// An invite: the inviter's name.
    case invitedBy(UserText)
    /// Nothing else is known.
    case roomId(RoomId)
}
```

Rules:

1. `m.room.name` with valid non-empty content (after trimming whitespace).
2. `m.room.canonical_alias` `alias`, if valid.
3. Heroes: `server_hint.heroes` if present, else up to 5 joined or invited
   members other than the user ordered by user ID (byte order of
   `room_member.user_id`, read through `room_member_by_membership` with at
   most five rows per membership); their `member_display` names, with
   `others` from the room's joined plus invited count (local when member
   coverage is complete, from `room_member_count` less the user's own row,
   else the hint).
4. `empty` when no other members, with the names of members who left.
5. Invites: `invitedBy` (9.2); unknown rooms: `roomId`.

`name_source` records which rule applied, so a heroes-derived name while a
name event exists can be detected as an anomaly (S5).

### 10.3 Latest event

`latestEvent(room)` candidates are main-sequence events (thread replies
excluded) of display types: `m.room.message`, `m.room.encrypted`, `m.sticker`,
`m.poll.start`, call invites, own membership changes and invites. Rules
(table-tested):

| Situation | Preview |
|-----------|---------|
| Candidate edited | Effective (edited) content. |
| Candidate redacted | Previous candidate (preview never shows redacted content, C90). |
| Candidate undecryptable | "Encrypted message" state, recomputed when it decrypts (C87). |
| Outgoing item newer than the latest placed candidate | The outgoing item with its phase (sending, failed). |
| Hidden or state events newer than the candidate | Ignored. |
| `m.server_notice` message in a room without the `m.server_notice` tag (9.9), clear or decrypted | Not a candidate, so the previous candidate stays; an edit into one is ignored (the candidate shows its own content). A write of the room's `m.tag` finds the pointer again by the bounded scan from the newest item, in the same transaction (CR-W7-15). |
| Candidate sent by a user in `ignored_user` (not a state event: a message, an encrypted event, a sticker, a poll, a call invite) | Not a candidate, so the previous candidate stays; an ignored user's state candidates (an invite they sent) still qualify, as the spec keeps state visible. Ignoring or unignoring finds the pointer again by the bounded scan from the newest item, in the same transaction that wrote `m.ignored_user_list`, for every room that write marks: the rooms where the user holds any membership in a joined room, the rooms whose stored preview is the user's event and the rooms where the user has a placed main-sequence event newer than the stored pointer (any, when the room has no pointer; read from the items after each pointer), as well as the invites, DMs and shared rooms 9.9 lists (CR-W12-83). |
| Candidate the room's activity line choices hide (`app.fabric.activity_lines`, account's and room's, as stored from sync; DESIGN 3.8.8.7): joins-and-leaves activity such as another user's invite or the account's own join or voluntary leave, or a message, sticker, poll or call invite whose content does not decode while unsupported events are hidden | The previous eligible candidate stays. Incoming invitations and moderation notices about the account stay eligible. A write of the room's document, or of the account's that changes either kind (it marks every summarised room), finds the pointer again by the bounded scan from the newest item, in the same transaction. |

The preview text is produced by FabricRichText's plain-text projection with
reply fallbacks stripped, truncated to 200 characters, and sealed for
encrypted rooms (2.4).

Cost (attack R1-P5): `room_summary.latest_event_nid` is a maintained pointer. A
newly placed event replaces it only when it is a candidate type newer than the
pointer (O(1)); a hidden or state event never triggers a scan. Only when the
pointed-to event stops qualifying (redacted, an edit makes it hidden, it
decrypts to a hidden type) does `apply` scan backwards from it, and only when
the commit wrote the room's `m.tag`, the account's `m.ignored_user_list` or an `app.fabric.activity_lines` does
it scan from the newest item, at most 200 items; if none qualifies within the bound, `latest_kind` becomes `none` with
`preview_state = none` and a `latestEventScan` job mark finds the candidate in
chunks.

### 10.4 Activity key

`(bump_commit, bump_ts)`: when a commit places a bump-type event (the
candidate types of 10.3 except own read receipts) at a room's live end through
the sync stream, or creates an outgoing item, `bump_commit` = that commit's
sequence number and `bump_ts` = the event's `origin_server_ts` clamped to
`[0, receive time]` (only a tie-break inside one commit, where the server gave
no order between rooms). Pagination, context and fetched events never bump.
Invites bump with the commit that delivered them. Commit order is server
arrival order, so the key is monotonic and comparable across rooms (R3).

### 10.5 `RoomListOrder`

| Element | Rule |
|---------|------|
| Membership in the list | Joined, invited and knocked rooms, and held rooms (below); other left and banned rooms and tombstoned predecessors with a joined successor are excluded; invites from ignored or blocked inviters are excluded. |
| Held rooms | Owner decision 16, answer 18 (CR-W3-14): a room whose own membership becomes `ban`, or `leave` sent by another user (a removal), over a previous `join` stays listed as a held room until it is forgotten (`sync.membership` forget, whose recording ends the hold) or removed from the list. The previous membership is the one the own member event's `unsigned.prev_content` states, else the one the store held before it. `held_room` keeps the kind (`removed`, `banned`), the event's sender and its stated `reason`, read through `RoomFacts.hold(of:in:)` (the Conversation menu, Details, the [C14] composer bar) and `RoomListRow.standing` (the list). An unban (a `leave` by another user over a held ban) turns banned into removed; a join, an invite or a knock ends the hold, so the room becomes a member's or an invite row; a `leave` the user sent, from this Mac or another device, drops the room. The own member event is the last one in the state block or the replayed timeline, else the last one in the timeline: a server can list a room as left with a `state_after` taken before the removal, which only the timeline carries (tuwunel marks the user left before it sets the room's current state), so the membership is read back from the server (9.1) and the timeline's event still gives the sender and reason. A membership decided with no own member event in the delta (a section read back from the server whose timeline lacks the event, an intent's recorded outcome) names no sender, so it never starts a hold. Held rooms survive relaunches and continuity resets, which delete nothing (6.8); a new store learns them from the skeleton's `include_leave` (6.5). Remove from List (`RemoveHeldRoomCommand`, `sync.removeHeldRoom`, W14.3's `RoomActions.removeFromList`) sends no request: in one transaction it drops the hold and writes the forgotten-room compaction mark (16). A held room keeps the section and position its tags give it. |
| Sections | invites, favourites (`m.favourite`), rooms, low priority (`m.lowpriority`), server notices; a room with several tags takes the first in that order. Inside favourites, low priority and server notices the rooms follow the `order` of the tag that chose the section (`tags.md`: 0 first, rooms without an `order` after those with one), then activity (CR-W3-15). |
| `sort_key` | Bytes: section (1 byte), then the room's 33-byte tag-order key: an order presence byte (0 with an order, 1 without), the order (8 bytes: the IEEE 754 bits with the sign bit set for a positive number and every bit flipped for a negative one, zero without an order), `UInt64.max - bump_commit` (8 bytes), `UInt64.max - bump_ts` (8 bytes), room_nid (8 bytes). A received order outside [0, 1] sorts where its number falls and is never written back; an order that is not a finite number counts as none; `-0` is `0`. Invites and rooms carry no order. The comparator is `memcmp`: a total order by construction; uniqueness is a database constraint (R3, R4). Sync version 3 rewrote stored 25-byte keys to this layout in its schema step (with no order, so the list never mixes layouts) and named every listed room in `room_list_rekey`, whose `RoomListRekeyJob` (`anyOwner`, urgent, 200 rooms a chunk) writes each entry again with its order and user tags. |
| User tags | `TagName.meaning` classifies a tag by the spec's namespaces: `m.favourite`, `m.lowpriority`, `m.server_notice`; any other `m.*` ignored; `u.<name>` a user tag shown as `<name>` (a bare `u.` ignored); a `tld.name.*` name (three or more dot-separated segments, the first two not empty) ignored as another client's namespace (Fabric defines none); any other non-empty name a user tag shown as written; a name over 255 bytes ignored. Each listed room has one `room_user_tag` row per user tag, keyed like `sort_key` without the section but with that tag's own `order`, written in the commit that writes the room's entry; names are told apart by their UTF-8 bytes, so two names that differ only in how a character is encoded (a precomposed and a decomposed accent) are two tags, as `m.tag` keys them. `UserTagReads.tags(in:)` lists the account's distinct user tags by display name; `UserTagReads.rooms(tagged:probe:in:)` and `RoomListPages.firstPage(tagged:limit:)` read the rooms under one tag in that tag's order, the row's cursor being its position under the tag; both change only with a `roomListOrder` mark (CR-W3-15). |
| Incremental | Only rooms whose summary, unread rows, membership or hold changed are rewritten, with the rooms whose successor chain reaches one of them within 64 links (9.8): O(k log n). Those predecessors are found by seeking `room_summary_successor` from each changed room and each predecessor found, so a commit never reads a row per stored room (Law 11). An `m.tag` change of an `order` alone changes `room_summary.tags`, so the room's entry and user-tag rows move in the same commit. |

### 10.6 Queries

The times are reported targets (17, backbone Law 22, owner decision 18), never the mechanism or a gate; each row
names the count that protects it or says *report only* with the reason.

| Query | Statement shape | Target (reported) | Protected by (gating count) |
|-------|-----------------|-------------------|-----------------------------|
| First page (launch) | `room_list_entry` ordered by `sort_key` `LIMIT 60` joined with `room_summary`, `room_unread` (scope 1) and `held_room` (the row's standing) | 5 ms for 2,000 rooms | The same SQLite steps at 100, 1,000 and 10,000 rooms and the 60 most recent rooms on each (`RoomListVolumeTests/firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms`) |
| Filtered list | the same with predicates `directness`, tag, `room_nid IN (SELECT room_nid FROM space_closure WHERE space_nid = ?)`, unread, invite | 10 ms | *Report only* until a count test lands (CR-W13-123): the statement is the first page's seek down the list order with predicates, so its steps follow how many rooms the predicates skip and no count independent of the account applies, and `room_list_entry` and `space_closure` are not among the large tables the plan check refuses to scan (`StatementPlanTests/hotStatementsNeverScanLargeTables`); no report scenario measures it yet |
| User tag (Tags filter) | `room_user_tag` for one `tag_name` ordered by its `sort_key` (index `room_user_tag_order`) joined with `room_list_entry`, `room_summary`, `room_unread`, `held_room` | 10 ms | *Report only* until a count test lands (CR-W13-123): the read seeks `room_user_tag_order`, but no test counts its steps at two store sizes and `room_user_tag` is not among the plan check's large tables; no report scenario measures it yet |
| Section and space badges | `SUM(...)` over the same predicates, so a badge always equals the rows it summarises (R9, U8) | 5 ms | *Report only* (CR-W13-123): a badge sums every room its predicates select, so its work grows with the rooms of the section or space by design and no count independent of the account bounds it; no report scenario measures it yet |
| Room switcher | `room_directory_word` (1-2 characters, prefix) or `room_directory_tri` (3+ characters), D16 | under 16 ms for 5,000 rooms | *Report only* until a count test lands, as in 17 (CR-W13-123): the word and trigram tables are not among the plan check's large tables |

Every list page carries `StreamFreshness` and, per row, `send_queue` and
`health`, so failed sends and degraded rooms are visible regardless of the
space filter (R12).

---

## 11. Receipts and unread counts

### 11.1 Receipts

| Rule | Mechanism |
|------|-----------|
| One row per (user, receipt type, thread) | `receipt` primary key; `m.read`, `m.read.private` and unknown types kept (raw type). |
| Latest event, monotonic position | Each row keeps two facts: `event_nid`, the event the server's latest receipt for the key names, whether or not that event is placed; and `resolved_key`, the greatest main-sequence `OrderKey` any receipt of the key has named. An incoming receipt always sets `event_nid`, and raises `resolved_key` when its event is placed in `main` at a greater key. The merge transaction that places an event in `main` raises `resolved_key` of every receipt and `fully_read` row whose `event_nid` it is (7.3 step 5). So a receipt for an event in a gap, an island or a quarantined delta is never lost: it takes effect in the transaction that places the event, before the ledger evaluates it (attack R3-INTEGRITY-03). |
| Never decreases | `ReadPosition` (11.3) reads only `resolved_key`, which never decreases; a receipt naming an older or unplaced event changes nothing it reads (U2, C43). |
| Coalesced | The normaliser keeps the latest entry per key within one batch (Law 21). |
| Compact | Others' receipts are one row per (user, type, thread) per room; rendering resolves only the visible window's receipts (U12). |

### 11.2 What counts as unread

`UnreadRules.counts(event, effective, thread, ownUser, ignored)` is the one
classification, used by counts (which the room list shows), the ledger (PN),
receipt targeting and the timeline's mention mark: `EventHighlights` asks it, for
each row of a timeline window, whether the push rules highlight the event, so
the mark, "mentions you" and PN's highlight records hold the same messages
(DESIGN C6, CR-W14-42):

| Event | Counts |
|-------|--------|
| `m.room.message`, `m.sticker`, `m.poll.start`, `m.room.encrypted` until decrypted (then by inner type), call invites | yes |
| Own events, events from ignored users, redacted events | no |
| `m.replace`, `m.annotation`, poll responses and ends, `m.reference` folds | no |
| State events, `m.room.member` | no |
| Unknown types | no |
| `m.server_notice` messages in a room without the `m.server_notice` tag (9.9) | no |
| Malformed events kept inert (6.4 "Item isolation", `event.decode = malformed`: content that breaks its type's grammar, or an event over the size cap) | no (BB CR-W13-3) |

The last row is `ServerNoticeRoom`, the predicate of 9.9, which the timeline
and thread surfaces, the room-list preview (10.3, as a latest-event rule of its
own) and the activity key (10.4, whose bump types are 10.3's candidates) apply
as well. The search index does not apply it (14.2, CR-W7-15).

### 11.3 Counts

```swift
/// A count with its certainty (refines backbone 5.5, see section 22, row 22.1).
package enum UnreadCount: Sendable, Equatable {
    /// Every event after the effective receipt is stored and classified.
    case exact(Int)
    /// A lower bound; the causes say why.
    case atLeast(Int, UnreadUncertainty)
}

/// Why a count is a lower bound; several may hold.
package struct UnreadUncertainty: Sendable, Equatable {
    /// The causes.
    package let causes: Set<UnreadUncertaintyCause>
}

/// One cause of uncertainty.
package enum UnreadUncertaintyCause: Sendable, Hashable {
    /// A gap lies between the effective receipt and the live end.
    case gap(GapID)
    /// The user's own receipt for this scope is not loaded yet (bootstrap).
    case ownReceiptUnknown
    /// Some counted events are undecryptable, so notify and highlight may be higher.
    case undecryptable(count: Int)
    /// Push rules changed and this room is queued for recount (4.2).
    case rulesChanged
}
```

Formula, per room and per scope (main, each thread with activity):

- Read position: `ReadPosition.effective(room, scope)`, one function in
  FabricSync used by counts and by PN's ledger (attack R1-B12). For `main`: the
  greatest resolved key among the user's unthreaded receipts and
  `main`-threaded receipts of types `m.read` and `m.read.private`, the newest
  own event in `main`, and the own join event; for thread R: the greatest
  among unthreaded receipts, thread-R receipts and the newest own event in R
  (spec threaded receipts; sending a message implies having read the room up to
  it). The own join event is the newest own join transition event
  (`OwnJoinKind.transition`, 9.1: the previous own membership was not `join`),
  never a later own profile change, which would cover post-join events and
  suppress their counts and notifications; when DC cannot classify the newest
  own join event (`unclassified`), the term is the newest classified
  transition, or absent when there is none (round 2: R2-NOTIFICATIONS-01). The property test `countsAndLedgerShareReadPosition` checks that for
  random histories the ledger withdraws exactly the candidates the counts stop
  counting.
- `unread` = number of placed events after the effective receipt in the scope
  (main: `event_thread = main`; thread R: thread R) for which `UnreadRules.counts`.
- `notify`, `highlight` = the same events evaluated by PN's `PushEvaluator`
  with a `PushEvaluationContext` from `PushContextSource` (21.2): decrypted
  content when available; an undecryptable event uses the envelope decision
  (PN 1.6.3), adds to `notify` exactly when the ledger would show a
  placeholder, and sets `undecryptable` (attack R1-B13).
- A gap item between the effective read position and the live end sets `gap`
  and makes the count `atLeast`; PN's notification gap fill or the app's
  `gapPrefetch` job (5.5, bounded at 1,000 counted events) fills such gaps
  (U6).
- Room total (scope 1) = main + all threads (U3).
- `marked_unread` from room account data `m.marked_unread`, cleared locally
  when an unthreaded own receipt is sent or received (U13). The clear
  publishes nothing by itself and records the room in `marked_unread_clear`;
  a sent receipt that clears it comes with the reset intent of 11.5, and a
  received one leaves the server's value unknown until the reset on the next
  opening (11.5).
- Server hints (`server_hint.notification_count`) are used only as the floor
  of an `atLeast` count for an unencrypted room whose own receipt is unknown
  (U1); never for encrypted rooms and never to lower a local value (Law 17,
  C42).

### 11.4 Cost

Counting is incremental (backbone 2.3, attack R1-P5). `room_unread` stores, per
scope, the counts with their certainty, not the read position they were computed
from. A transaction that places k new events at the live end adds their
classifications (O(k)), whatever the scope's unread count, also to a row that is
a lower bound because a gap lies after its position or its own receipt is not
loaded yet: such a row keeps its oldest gap after the position (`certainty` bits
32-62), so one seek of that gap says the flag still holds, and a gap the same
batch appends (a limited batch) lies after every position, so every row takes
the flag. A row with the flag and no kept gap (every one a sync v5 build wrote,
and one a build before the gap bits writes after a downgrade) is recomputed on
its next append, and the projection audit compares the kept gap only where a row
records one, so such a row equals its rebuild while its counts and flags are
right and an upgrade reports and repairs no room for it. A row whose kept gap was closed, whose bootstrap chunk is done, or
that is the main row of a room the server sent counts for (the row may be
floored by them, U1, whatever the room's encryption is now) is recomputed
instead, as is a scope whose position moved (an own receipt or marker, an own
message, the own join) and one holding a redacted or decrypted event or one
moved into a thread, since without the old position there is nothing to
subtract from (`UnreadCounts`). A timeline change that places no event in main
recomputes every scope with a row: an eviction (16) replaces pages before main's
read position with a gap, which lies after the position of a thread whose own
receipt is older (a `thread_id: main` receipt moves only main's), and a limited
batch holding no event records its gap with nothing appended, so a kept gap may
no longer be the oldest and a row without the flag may need it. The recount walks from the live end down to the
position and stops after 1,000 counted events (events that do not count, such
as reactions, are passed on the way); the receipts and the own-join term it
starts from are point lookups and, for a join no unsigned field classifies, the
user's own member events (`event_member_key`), so its cost never grows with the
room's history beyond that walk. Other users'
receipts are not an input (`othersReceipts`, backbone 2.3), so a busy room's
receipt traffic costs nothing here. Events placed anywhere but the live end (a
page of older history, a fold) rebuild the room, except a page lying wholly at or
before the read position of each of its events' own scope (main, or the event's
thread, whose position may lie below main's): such a page counts nothing, so no
scope is recomputed for it, and the room's other marks are handled as in any
transaction (an own receipt the page resolved marks `receipts`; a redaction it
holds of a later event marks that event; a thread root it brings moves later
replies into the thread). A page is judged against each scope's receipt and
own-join terms, which the effective position is at or above; a scope without
either, an event above its scope's bound, or an own join the same transaction
placed rebuilds the room (`HistoryPage`, `HistoryPageCountsTests`; before
2026-11-16 every page rebuilt the room, about 44,000 statement steps a page).
Whether events are at the live end is first asked of one item: any item after
the oldest placed event that an earlier transaction inserted means elsewhere
(`EarlierItemAfterQuery`), so a page does not read the room's tail; a page's
counting work does not grow with the room (`UnreadApplyWorkTests`).
A row over the cap also keeps its count through a page whose events lie below
every event stored before (a room with no read position paged to its start):
its newest 1,001 counted events are all newer, so a recount stops before the
page, own messages in it included; only its gap facts are taken again, the gaps
after its receipt and join terms. A page between stored events (into a newer
gap) is counted again, since it may hold events among the newest 1,001.
A scope
with more than 1,000 unread events reports `atLeast(1000, ...)` with the same
cause set. A write of the room's `m.tag` recounts the room, since the
`m.server_notice` tag decides whether its server notices count (9.9, CR-W7-14).
A write of the room's own `m.room.member` state key recounts the room as well:
the own-join term starts at that key's event (11.3), so a member list that names
a join a page placed earlier (a lazy server delivers the join without the user's
member event, 9.1, and the member list after the join's page) moves every scope's
position although no event is placed, and a key naming a join that is not placed
can move it back past events of threads with no row (W13.1's `lazy-everywhere`
cell: the counts kept the gap the batch gave while a rebuild counted exactly from
the join).
A change of the room's bootstrap state (`room_meta.bootstrap`, 6.5) recounts
every scope with a row: it decides whether a scope without a stored own receipt
carries `ownReceiptUnknown` (11.3), so the write that changes it marks `receipts`
at the room. A chunk response that does not mention a planned room marks the room
done in a commit that marks nothing else of it, and its rows kept a flag a rebuild
no longer sets (CR-W13-132, `JoinBatchOrderCountsTests`).
`rebuild` (repair, audit) recomputes from primary data with the same
per-event classification function. FabricBench seeds 40 rooms with 1,000+
unread events each and receipt traffic (17); `UnreadApplyWorkTests` gates the
same pass by its SQLite steps, with a gap after the position: a new message in
each of 40 rooms costs the same at 110 and 1,100 unread events per room, and in
one room at 110, 1,100 and 11,000; an own receipt's recount costs the same at 1,100
and 11,000 events, whether the walk stops at the cap or at the position; other
users' receipts cost none.

### 11.5 Own receipts and markers

Commands from presentation (which decides when the user has seen a message,
ES's attention gate) and from PN's notification actions: `markRead(room,
thread, upTo: EventId, kind: .read | .readPrivate)`, `setFullyRead(room, event)`,
`markRoomRead(room)` (one unthreaded receipt at the newest placed event of any
type not sent by the user, U4; when there is none, or the stored own unthreaded
receipt already covers it, no receipt and only the marked-unread reset), `setMarkedUnread(room, flag)` (a flag the account already holds changes
nothing: no echo, no intent, so PN's reset on every room opening costs a request
only for a room the server may still show as marked unread). The local flag is
the account's when it is the server's document or a value a `sync.publishMarker`
intent publishes; it is not after 11.3's local clear, which an own unthreaded
receipt makes in its own transaction when it finds the flag set. That clear
records its room in `marked_unread_clear`, and every write that makes the local
value the account's again forgets the room: sync storing the server's
`m.marked_unread` document (`RoomAccountDataIngest`, the room ingest and the
quarantine residue alike, whichever order a batch's receipts and account data
apply in), the command's echo, and the reset intent a clearing receipt command
ensures. While a `sync.publishMarker` intent of the room's flag is live, sync
does not store the server's `m.marked_unread` document at all: the local flag is
the value that intent publishes, and a document the server sends before the
publication lands (the echo of an earlier publication) would otherwise replace it
and become what `prepare` freezes, losing the user's latest choice; once the
intent ends, the next document the server sends is stored (CR-W13-89).
`MarkedUnreadStanding` therefore distrusts a local `false` exactly
while its room is recorded, so a reset after a receipt from another client that
never resets the flag is still published, while a receipt that cleared nothing
(the server's document already said `false`), a batch whose server document
follows its receipt, or an opening after a mark-read whose reset is already
queued or published costs no request (CR-W3-11). An
imported unthreaded receipt (`markRead` unthreaded, `markRoomRead`) whose echo
clears a set flag also ensures the `markedUnread` intent, which publishes
`false` (spec: marking a room read with a receipt resets the flag
simultaneously); that intent takes a fresh ID with the command's origin and
trace, since the receipt's intent holds the command's ID.

| Step | Detail |
|------|--------|
| Import | Compare the target with the stored own position first: a fully-read target is taken only when the room has no `fully_read` row, or the row's event is placed in main before the target and its `resolved_key` is before it too (a row at an unplaced event cannot be ordered, so it holds); a receipt target only when the stored own `receipt` row of the same type and thread has no `resolved_key` at or after it. A target that fails changes nothing (no outbox write, no echo, no intent), so a relaunch or a marker another device moved never sends an older position (CR-W3-17). Then upsert `receipt_outbox` only if the new key is greater than `desired_key` (never backwards); apply a local echo (an own `receipt` row) in the same transaction, so counts drop immediately; ensure one pending intent `sync.publishMarker` with idempotency key `(room, kind, thread)`. A guest's import (publication `heldLocally`, 9.10) does everything but the intent; the upgrade publishes what is held. |
| Prepare (local) | Freeze the request for the current `desired_key` into the payload. |
| Send (remote) | `POST /rooms/{roomId}/receipt/{type}/{eventId}` with `thread_id`, or `POST /rooms/{roomId}/read_markers` for `m.fully_read` (and `m.read` together when both are pending). Value-idempotent. |
| Record | Set `sent_key`; if `desired_key > sent_key` (a newer read arrived meanwhile) return `.next(prepare)`, else `succeeded`. |

Profile `mustSucceed` (backbone 4.6); lane `.independent`, so a stuck message
send never delays a receipt. The agent never originates receipts on its own
(C5); it only forwards a notification's "mark as read" action as a command.

---
## 12. Send pipeline

### 12.1 Commands and intent kinds

| Command (backbone 10.4) | Intent kind | Lane | Profile | Verification |
|-------------------------|-------------|------|---------|--------------|
| send (text, emote, notice, location, poll, sticker), reply, thread reply | `sync.sendRoomEvent` | `.serial(.room(id))` | `roomSend` (gives up after 8 counted attempts, backbone 4.6, CR-W12-75) | `response` (event ID), then reconciliation (12.6) |
| call signalling (ES: invite, answer, candidates, select_answer, reject, negotiate, hangup) | `sync.sendRoomEvent` | `.serial(.call(room, callId))` (backbone 4.3) | `roomSend` | `response` |
| (internal, EI) in-room verification event of a flow with another user: the request and every later `m.key.verification.*` event (EI 1.24) | `sync.sendRoomEvent` (payload version 2: `SendLane.verification(.request(to:) \| .flowEvent(peer:))`), queued by `VerificationRoomSends`, EI's `VerificationRoomTransport`, inside EI's transaction with an `outgoing` row of kind `verification`; while a request's row is neither sent nor failed, `ownRequest(to:in:)` reports it `unrecorded` (its content is a request to that user), so EI keeps an in-room event of the request whose event ID it has not recorded yet and ignores every other event of an unknown flow (CR-W7-24) | `.serial(.verification(room))` (backbone 4.3): never behind a room message parked on the sharing policy, since verifying a user is one way to release it (EI 1.18) | `userVisible` | `response`; the request's recording hands its event ID to `VerificationService.recordInRoomRequest` (the flow's ID). Encrypted with `SendPurpose.verification(peer:)`. A request to a user without a direct chat (9.5's lookup) creates one through `sync.openDM` with the purpose `verificationRequest`, whose settle step queues the request; the request's prerequisites (12.4) hold it until the chat is confirmed in room state. A definitive failure (`notJoined`, a refusal, a local fault) never waits for the user, who has no echo to retry or cancel: `failing` hands it to `VerificationLaneFailures` in the failing transaction, which deletes the item's row and the rows of the flow's later events still queued (their intents are discarded with it, `FailureHandling.handledByOwner(discarding:)`) and tells EI (`report(.sendFailed(reason))` for a flow event, `recordUnsentInRoomRequest(to:chat: .room(room))` for a request); the lane moves on (CR-W7-9). A `sync.openDM` with the purpose `verificationRequest` that fails for good is handed to EI the same way by `OpenDMKind.failing` (CR-W7-10) |
| send media | `sync.sendRoomEvent` with media steps | same | `roomSend` | same |
| react, edit | `sync.sendRoomEvent` (relation); a reaction's key is qualified with the emoji presentation selector and a key the user already gave is never sent again (8.4, CR-W12-77); `400 M_DUPLICATE_ANNOTATION` on an annotation means already reacted: the item ends done (12.4) | same | `roomSend` | same |
| (internal) record the emoji a send used (`recent_emoji.md`) | `sync.sharedDocumentEdit` `m.recent_emoji` `used(emoji)`, queued by `sync.sendRoomEvent`'s command import in the same transaction: a reaction's key when it is one emoji, each distinct emoji of a text, emote or notice body in order of first appearance (at most 10), none for an edit; source `internalWork` | `.serial(.sharedDocument(key))` | `userVisible` | as the edit row below |
| redact | `sync.redact` (a guest's goes through `PUT /send` as `m.room.redaction`, 9.10); `prepare` freezes the request (it runs only when the `PUT` can go out at once) and writes the row `sending`; a definitive failure never holds the lane: `failing` keeps the row `failed` as the refusal and removes the intent (`handledByOwner`), 12.7, CR-W12-76 | same | `roomSend` | `response` |
| retry, cancel send | engine operations on the intent | | | |
| set state (name, topic, avatar, join rules, history visibility, guest access, enable encryption; pinned events, power levels and server ACLs are shared documents, 13); removing the room photo is `m.room.avatar` with content `{}` | `sync.setState` | same | `userVisible` | `observation(10 s)`, then `readBack` (`GET /state/...`) |
| set the room photo (command `sync.setRoomPhoto` `{room, image, w?, h?}`: one image staged as 12.5 stages an attachment) | `sync.setRoomPhoto`: `checkLimits` (`m.upload.size`, C91), `createMedia`, `uploadImage` (always the plaintext: room state is never encrypted, so the staged ciphertext is decrypted into the 0600 temporary file even in an encrypted room), sharing the attachment's upload code (`MediaTransfer`: the `M_UNRECOGNIZED` fallback, expired media IDs replaced once); the upload's recording queues `sync.setState` of `m.room.avatar` `{url, info: {mimetype, size, w, h}}` and the staged image's `sync.stagedMedia` hold in the same transaction, so a relaunch between the upload and the write neither loses the write nor uploads again; a definitive failure leaves the lane (`failing` = `handledByOwner`) and the sweep deletes the staged image (CR-W7-27) | same | `userVisible` | `response`; the queued write as `sync.setState` |
| join, leave, invite, kick, ban, unban, knock, forget (a guest's invite, kick, ban and unban go through `PUT /state/m.room.member/{user}`, 9.10) | `sync.membership` | same | `userVisible` | `observation(30 s)`, then `readBack` (`GET /state/m.room.member/{user}`); both count a membership that can only follow the accepted change (an invited user already joined) and, after a refusal, only the requested membership or one that satisfies it (CR-W7-17). An invite to a room the store knows is encrypted depends (`mustAttemptFirst`) on the `e2ee.shareHistory` its import creates, unless the room's history visibility is known to keep history from new members; a guest's creates none (`DataCoreProfile.inviteHistory`, EI 1.30, D7). A member's join or knock by room ID sends its servers under one query parameter (`JoinRouting`, CR-W14-24, CR-W14-43): `via` when the versions the store last recorded for the server (`SendContext.versions`, the owner's facts refresh) include v1.12 or later, `server_name` otherwise and while they are not known (`joining.yaml` and `knocking.yaml` add `via` in v1.12; v1.12 deprecates `server_name`, MSC4156, and v1.14 removes it, MSC4213), never both. |
| create room | `sync.createRoom` | `.independent` | `userVisible` | `response`, then a settle step that queues, for a room created inside a space, the space's `m.space.child` edit (CR-W12-98) and observes the own join placed by sync (CR-W7-7), and queues the room's first message when the command carries one (New Message to several people, through `FirstMessageSends` as `sync.openDM` does); payload and command version 2 carry the space, command version 3 the first message; unknown outcome: `verify` finds a joined room whose `m.room.create` carries the key (D11) |
| open DM | `sync.openDM` (9.5; payload version 2 adds the purpose `verificationRequest`) | `.independent` | `userVisible` | as create room, plus 13; a definitive failure of the purpose `verificationRequest` never waits for the user: `failing` hands it to EI as an unsent request (CR-W7-10) |
| edit account data, tags, ignore, unignore, power levels, space children, push rules, secret-storage documents (EI) | `sync.sharedDocumentEdit` (13; payload version 2, and version 2 of the command `sync.editSharedDocument`, add the `app.fabric.activity_lines` edits, DESIGN 3.8.8.6, so an older build holds such an edit unread; EI's `sync.identityDocumentEdit` stays at version 1) | `.serial(.sharedDocument(key))` | `userVisible` (`mustSucceed` for EI's documents) | `readBack`; `resumption` = `.rebaseFrom(.fetchLatest)` (inside EI's identity-operation kind, that kind's own `resumption`, 13.2) |
| mark read, read marker, receipt, marked unread | `sync.publishMarker` (11.5) | `.independent` | `mustSucceed` | `response` |
| typing | `sync.typing` (coalesced per room, latest state wins, 10 s server timeout): command `sync.setTyping` `{room, typing}` overwrites the room's `typing_outbox` row one revision later and ensures one live intent per room; `prepare` freezes the newest state with its revision, `send` is `PUT /rooms/{roomId}/typing/{userId}` (`timeout` 10,000 ms while typing; ES 1.8.6 rule 11 refreshes a continuing typer 6 s after the last start, before this timeout runs out, and sends the stop at once on send or clear, CR-W10-13), recording acknowledges the revision and prepares again when a newer one exists, so a stop typed while the start is in flight goes out right after it; a definitive failure is dropped (`failing` answers `.handledByOwner(discarding: [])`, no failed row waits for a Retry nobody sees); a command for a room the store has never seen is ignored. ES's `ComposingCommands` submits the composer's typing signals in order (CR-W6-10) | `.independent` | `bestEffort` | `response` |
| presence | `sync.presence` (coalesced): command `sync.setPresence` `{presence, status?}` (`online`, `unavailable`, `offline`; `status` absent leaves the status message, `""` clears it, other text of 1 to 256 characters (`PresenceStatusText.maximumCharacters`; the spec sets no limit) sets it) overwrites `presence_outbox` the same way, keeping the stored `status` when the choice leaves it, so every publish sends the message the user last set (CR-W6-17); `send` is `PUT /presence/{userId}/status` with `status_msg` from the stored status (none while it is absent); the app's `/sync` requests, bootstrap chunks included, send the same choice as `set_presence` (6.3 step 2, 6.5, CR-W6-12); a definitive failure is dropped like typing's (CR-W6-10) | `.independent` | `bestEffort` | `response` |
| set or remove a profile field | not a DC kind: ES's `edge.profileEdit` (FabricAccount `ProfileEditOperation`, ES 3.2), on the account-security lane; a guest's is limited to `displayname`, and the name typed on the guest page is queued as one at creation (EI 1.36) | `.serial(.accountSecurity)` | `userVisible` | `response` |
| set or remove the own profile photo | not a DC kind: ES's `edge.profilePhoto` (FabricAccount `ProfilePhotoKind`, EI 1.34, CR-W5-18): the policy and the stored `m.upload.size` checked before any request, then `createContent`, the unencrypted upload of the picture staged under `staging/profile-photo/` (outside 12.5's sweep), and `avatar_url`; removal is `edge.profileEdit` | `.serial(.accountSecurity)` | `userVisible` | `response` |
| repair room | `sync.repairRoom` (6.9) | `.independent` | `maintenance` | local |
| (internal) refresh state after rejoin, unignore or a lagging `state_after` | `sync.refreshRoomState` (9.1, 6.10) | `.independent` | `maintenance` | local (snapshot apply) |
| load a partially loaded room's packs (the sticker picker opened, a `:` query of a composer) | command `sync.requestRoomState` (`RoomStateRequest`), whose import queues `sync.refreshRoomState` for a joined room whose coverage is not `full`, joining a live refresh (idempotency key `refresh:<room>`); a complete or unknown room needs nothing | `.independent` | `maintenance` | local (snapshot apply) |
| (internal) resolve unknown senders of a partially loaded room | `sync.resolveSenders` (9.3) | `.independent` | `userVisible` | local (state apply with the stream-wins rule) |
| load a partial room's whole member list (member list opened, mention completion started) | `sync.loadMembers` (9.3; CR-W6-19) | `.independent` | `userVisible` | local (bounded parts with the stream-wins rule; the last marks the list complete) |
| (internal) verify the own membership after a mismatch | `sync.verifyOwnMembership` (9.1; idempotency key `ownMembership:<room>`) | `.independent` | `mustSucceed` | local (the definitive own membership, while the stored one is still the one the mismatch saw) |
| (internal) carry settings to an upgraded room | `sync.migrateRoomSettings` (9.8) | `.independent` | `userVisible` | creates shared-document edits (13); a guest's copies its held direct flags instead (9.10) |
| (internal) notification gap fill | `sync.notificationGapFill` (7.4) | `.independent` | `mustSucceed` | local |
| fill older history at a stored gap (agent access 6.4: `read_messages` going older submits it through `QueryContext.local`, once per gap; command `sync.fillHistory` `{room, before: GapID, limit: 1...100}`, registered `.localOnly`, every value `read`, CR-W12-53 (2)) | `sync.fillHistory`: one step that hands the gap to the owner's `PaginationController` as a `visibleGap` demand of the command's limit (`PaginationPurpose.visibleGap`, so its pages follow 7.4's rules and the ledger's placement rule as a scroll's do; a fill of a post-horizon gap places its events once, AA 8.2); the controller is the lease's own, built in the owner assembly over the lease's page exchange (`HistoryFills`), so whichever process owns fills; a gap that is gone or not the command's room's, and an `unavailable` one, end it successfully with nothing sent; a fill that gives up is handed back (`failing` = `handledByOwner`), never kept failed for a Retry nobody sees (CR-W12-93) | `.independent` | `userVisible` | local (the commits) |
| report, alias, directory visibility, upgrade room | `sync.roomAdmin` | `.independent` | `userVisible` | `response` |
| invite by email address or phone number (EI 1.37 `AddressInvitations`: each address looked up first at the identity server) | a bound address: `sync.membership` invite of its Matrix user; an unbound email address: `sync.roomAdmin` `inviteByThirdParty(room, ThirdPartyInvitee)`, whose payload holds the identity server URL, medium and address and whose `invite_3pid` gets `id_server` and `id_access_token` from the identity session when the request is made (a refusal ends it before any request with `IdentityRefusal`'s code); in a new room, `sync.createRoom` with `CreateRoomCommand.thirdParty`, its `invite_3pid` built the same way and never stored (CR-W12-84) | as the kinds named | `userVisible` | `response` |
| remove a pusher (Settings › Notifications, `pusher.yaml` `"kind": null`) | `sync.removePusher` (`RemovePusherCommand(PusherIdentity)`: the app ID and the opaque `PusherKey` the list gave): one `POST /pushers/set` `{"app_id", "pushkey", "kind": null}`, idempotent, `M_NOT_FOUND` is already done (CR-W12-85) | `.independent` | `userVisible` | `response` |

### 12.2 Lanes and dependencies

| Rule | Detail | Failure mode |
|------|--------|--------------|
| One ordered queue per room | `.serial(.room(id))`; one in flight; display order = `lane_seq`. | C54, sending mode 3 |
| A failed or blocked head blocks the room | It stays visible with its reason until retried or cancelled; later items show "waiting". No skipping. The verification lane is the exception: its items have no echo to retry or cancel, so a definitive failure goes to EI's flow in the failing transaction and the item leaves the lane (`SendRoomEventKind.failing`, 12.1, CR-W7-9). A `sync.membership` change the window follows to its answer (Invite People, `/invite`, Leave, Decline) has no row to retry or cancel either: once the window said why the server refused it, the window's owner removes it (ES `FailedIntentDismissal`, CR-W12-68). | C54, matrix-rust-sdk#6843 |
| Media keeps its position | Upload steps are steps of the item; text sent after a photo waits for the photo. | C33 |
| Relations to pending events | An edit, reaction, redaction or reply whose target is an outgoing item stores `target_txn`; the dependent intent has a `mustSucceedFirst` dependency on the target's intent and resolves the target event ID in its prepare step. | sending mode 10 |
| Key shares before the event | EI's contract (21.2, EI 1.17) in two steps: `prepareShares` ensures the room's outbound session, creates the key-share intents and returns `SharePreparation.ready(session: OutboundSessionRef, dependencies:, outcome:)`; the send records the dependencies as `mustSucceedFirst` and the `OutboundSessionRef` in its payload in the same transaction. After they succeed, `encrypt(prepared: ref)` encrypts with exactly that session or throws `EncryptFailure.sessionReplaced` (the room's session row holds another session, or a rotation trigger has marked it retiring), which sends the intent back to `prepareShares`. `encrypt` never rotates and never creates a session, so an event can only ever be encrypted with a session whose shares it depends on, also when a call lane and the room lane share the room's session or an ownership change happens between the two steps (attacks R1-IC-06, R1-B6). Withheld recipients count as done (EI decides). | C39, C41 |
| Custody before any outbound crypto output | Every remote step of a DC kind that sends an outbound crypto output (the room-event `PUT` of an encrypted send, a to-device `PUT` or a key upload issued by a DC kind) first awaits EI's `CustodyMirror.ensure(atLeast: output.watermark)`. The local step that produced the output (`encrypt`, 12.4) commits the transaction's custody watermark (`identity_binding.watermark`) with the ciphertext, so the watermark survives a crash or handover with the frozen bytes. The await is a readiness wait, not a park (backbone 4.4): it writes nothing, resumes by itself on unlock, wake or the next successful write, and is repeated by whichever owner resumes the step; the mirror is normally already written by the post-commit hook (15), so the wait costs nothing (EI 1.7). An encrypted send also checks that the mirror is writable among its prerequisites before it freezes (12.4), so a send typed while the keychain is locked stays unfrozen and editable (attack R3-INTEGRITY-11). | R2-INTEGRITY-03, R3-INTEGRITY-11 |
| Slow remote servers affect only their devices | EI's per-device share intents retry independently; the room event waits only for shares whose outcome the policy requires (EI). | C31 |

### 12.3 Outgoing state

```swift
/// The send state of an outgoing item, persisted in `outgoing.phase` with its reason (sending mode 6).
package enum OutgoingPhase: Sendable, Equatable {
    /// Recorded; waiting for its turn in the room's queue.
    case queued
    /// Waiting for prerequisites (12.4) with the one currently unmet.
    case waiting(Prerequisite)
    /// Uploading media; bytes done of total.
    case uploading(done: Int64, total: Int64)
    /// Encrypted or frozen; request in flight or about to be.
    case sending
    /// The server returned this event ID; awaiting placement (12.6).
    case sent(EventId)
    /// Needs the user: policy, size, permission (C69).
    case blocked(SendBlock)
    /// Definitive failure with the server's reason; retry offered when meaningful.
    case failed(SendFailure)
    /// Cancelled (or, failed, deleted) after a file of it reached the server or may have: the message was never sent,
    /// and the row, which has no intent left, stays as the window's notice of what the server kept until the user
    /// dismisses it (12.7).
    case withdrawn(LeftUpload)
}

/// What a waiting send needs.
package enum Prerequisite: Sendable, Equatable {
    /// The user's own join must be observed in the store.
    case ownJoinObserved
    /// The room's encryption state must be known (state fetch in progress).
    case encryptionKnown
    /// Membership must be complete for recipient computation (member fetch in progress).
    case completeMembership
    /// A target outgoing item must be sent first.
    case targetSent(TransactionId)
    /// Key shares to recipients must finish (EI).
    case keyShares
    /// EI's custody mirror must be writable (EI 1.7): an encrypted send waits here, unfrozen and editable,
    /// while the login keychain is locked.
    case custodyMirrorWritable
}
```

`SendFailure` keeps the server's code (`rejected(ErrorCode)`), except for the
two limits whose members the user must see, which keep them: `userLimited(UserLimit)`
(`M_USER_LIMIT_EXCEEDED`: `info_uri` when it is an `http` or `https` URL,
`can_upgrade`) and `resourceLimited(ResourceLimit)`
(`M_RESOURCE_LIMIT_EXCEEDED`: `admin_contact`, the error's `error` text). A
media ID, a file upload or a `transmit` the server refuses with one of them
answers the remote step with the refusal, and its recording sets
`failed(...)` and fails the intent with the code (C54). The detail JSON stays
`{"failure": "rejected", "code": ...}` with the error's own members beside the
code (`info_uri`, `can_upgrade`, or `admin_contact`, `error`), so a row written
before the members existed still decodes (CR-W6-16).

`SendFailure` also has `noAnswer`: the server kept failing (errors, no
answer) until the `roomSend` profile gave up after its bounded backoff
(`instant_messaging.md` 143 to 147, CR-W12-75), shown as "Not delivered" with
Try Again. A room or call send that fails for good gets its failed phase in
the failing transaction (`SendRoomEventKind.failing`): `rejected(code)` for a
rejection, `noAnswer` for a give-up, `localFault` otherwise
(`SendFailure.of(_:)`), unless a local step already wrote `blocked` or a
`failed` reason of its own (`notJoined`, `targetGone`, ...), which stays. The
item still waits for Try Again (`RoomActions.retryOutgoing`, which submits
`sync.retryOutgoing` and shows it `queued`) or Delete Message
(`RoomActions.discardOutgoing`, `sync.cancelOutgoing`), and blocks the room's
lane until then (12.2).

`RoomSummary.send_queue` is `failed` when any outgoing item of the room is
`blocked` or `failed`, `pending` when any is in another phase (in-room
verification items, kind 11, never count: the flow is what the user sees of
them, CR-W7-9; nor does a refused redaction, kind 5 `failed`, which left the
room's lane as it was refused and which the window's alert reports,
CR-W12-76; nor does a `withdrawn` item, the notice of a cancelled upload, which
is not on its way and is never the room's preview, 12.7); the room list
shows it in every space filter, and `OutgoingRepository.failedItems()` backs
the global "not sent" list (sending mode 6, R12), which lists no redaction.

### 12.4 `sync.sendRoomEvent` steps

| Step | Placement | Action |
|------|-----------|--------|
| `prepare` | local | Payload holds plaintext content (built from `JSONValue`, unknown keys kept), `TransactionId` (backbone 4.5), room, relation target. Size check: the encoded content plus envelope under 65,536 bytes, else `blocked(.tooLarge)` immediately. |
| `awaitPrerequisites` | local, re-evaluated on change of the store or of the custody mirror's state | Own membership `joined` observed; encryption state known (else step `fetchEncryptionState`); if encrypted, members complete (else step `fetchMembers`, or `waiting(.completeMembership)` while the room awaits the refresh a lagging `state_after` asked for, 6.10, or while a stream delta of the room is being applied in state parts, 6.7) and EI's custody mirror writable (`waiting(.custodyMirrorWritable)` otherwise; EI 1.7 publishes the state); relation target resolved. Encryption and membership are read through `RoomFactsSource`, the same functions EI uses (C35, C50). |
| `fetchEncryptionState` | remote, idempotent read | `GET /rooms/{roomId}/state/m.room.encryption/?format=event`; 404 records `unencrypted(.stateEndpoint404)`, the room's `m.room.encryption` state event records `encrypted` (9.4). Any other answer (a server that ignores `format` and sends the content alone, another event) settles nothing and is the server's protocol violation, retried under the kind's policy, so the step never asks again at once (CR-W13-113). |
| `fetchMembers` | remote, idempotent read | `GET /rooms/{roomId}/members?at=<token>` (9.3). |
| media steps | see 12.5 | |
| `prepareShares` | local, re-evaluated on change | Encrypted room only: `EncryptionService.prepareShares` (EI 1.17); `waiting` keeps the intent in `awaitObservation` with the stored `ShareWait` and runs the step again on the first commit after its own that changed more than outgoing rows, or at EI's recheck time; the step opens the send's watch inside its own transaction, a change-feed latch that keeps only whether such a commit came, so an answer of the queries and claims it issued that commits before the engine schedules the send again ends the wait at once; the watch ends when the send leaves its waiting share step (the wait's end, a cancel, edit or failure, which also ends a running wait, a wait at another stage or commit, or a sweep of sends no longer pending) with no later step or lease end needed (`ShareWaitWatches`, CR-W13-136, CR-W13-138); `blocked` parks `blockedByPolicy` (EI reopens it in the transaction that acknowledges the change or verifies the user, EI 1.18; the user's retry stays available); `ready` records the dependencies and the `OutboundSessionRef`. |
| `encrypt` or `freeze` | local, `.freezesRequest` (backbone 4.3, 4.4): runs only when `transmit` can be issued at once (lane head, satisfied path, no retry delay, and for an encrypted room a writable custody mirror, rechecked here), so an item waiting offline, behind another item or on a locked keychain is never frozen | Encrypted room: `EncryptionService.encrypt(prepared:)` (EI) in the transaction advances exactly the prepared session's ratchet and persists ciphertext together with the transaction's custody watermark (12.2); `sessionReplaced` returns to `prepareShares`. Unencrypted (confirmed) room: the plaintext JSON bytes are frozen. Either way the exact request bytes commit before the request (backbone B3, C34). |
| `transmit` | remote, `PUT` with `txnId` | Encrypted room: first `CustodyMirror.ensure(atLeast:)` with the watermark committed by `encrypt` (12.2), a readiness wait that parks nothing (backbone 4.4; the mirror can only become unavailable here if the keychain locked after the freeze). Then `PUT /rooms/{roomId}/send/{eventType}/{txnId}` with the committed bytes; retries resend the same bytes and ID (backbone 4.5), each behind the same custody wait. A reaction (`m.reaction`) the server refuses with `400 M_DUPLICATE_ANNOTATION` (`event_annotations.md` 84 to 89: the user's annotation with that key exists) answers `SendResponse.duplicateAnnotation`, recorded by deleting the item's row (and with it its provisional contribution) and succeeding without an `event_txn` link, as a cancelled reaction ends, so it never fails at the head of the room's lane; the same code on any other event is a rejection like any other (CR-W12-75). |
| `record` | local | `outgoing.phase = sent(eventId)`, `event_txn` row; intent `succeeded`. |

### 12.5 Media

ES prepares the file in the app before submitting (backbone 10.4, ES 1.5.7):
it streams the file through EI's `AttachmentCipher` (fresh key and IV per
file, EI 1.29) into `staging/` as staged ciphertext under a random file name,
generates a thumbnail at 2x display size with orientation applied and integer
dimensions (staged the same way with its own key and IV), and submits the
command with a `MediaPlan` whose content is `StagedCiphertext { file,
encryption }` (the `EncryptedFile` without `url`) in the sealed command
payload, with sizes, mimetypes, dimensions, duration and waveform from
metadata. No plaintext copy of an outgoing file is staged (attack
R2-NOTIFICATIONS-17). Whether the upload is an encrypted attachment is decided
only by DC's send through `EncryptionService.decide`, the same decision as the
event's (C94). DC's steps:

| Step | Placement | Action |
|------|-----------|--------|
| `checkLimits` | local | Compare sizes with the `m.upload.size` of the account's stored server facts (`ServerFactsRecord`, refreshed by ES's `ServerFactsJob`), read inside the step's transaction through `UploadLimitSource` (FabricRuntime's `StoredUploadLimit` in every role, CR-W12-86); over the limit: `blocked(.tooLarge(limit))` before any transfer (C91). Unknown (never recorded, a guest, a server stating no size): the server's 413 decides. |
| `decryptForUpload` | local (room confirmed unencrypted only) | After `decide`: streams the staged ciphertext through EI's `AttachmentDecryptor` (EI 1.29) into a 0600 temporary file under `TMPDIR/Fabric/<pid>/` (used only after `finish()` reports `.hashMatches`), used by the upload and deleted when the upload step returns, however it ends (a cancel, and a quit's teardown, which cancels the step, included); when a process runtime's run starts it deletes the `Fabric/<pid>` folders of processes that no longer run, listing `TMPDIR/Fabric/` only, which a crash or kill left (`TemporaryPlaintextRoot.sweepEnded`), never a running process's folder, since one process can hold several runtimes. An encrypted room skips this step and uploads the staged ciphertext as-is. |
| `createMedia` | remote | `POST /_matrix/media/v1/create` returns an `mxc` reserved for the upload; persisted with its `unused_expires_at` when the server states one (backbone 4.5; payload version 4, CR-W7-26). A server answering `M_UNRECOGNIZED` (or 404/405 without a Matrix body) switches every part still without one to `direct` (ES 1.3.8, CR-W7-13). |
| `uploadThumbnail`, `uploadFile` | remote, `TransferSender` | `PUT /_matrix/media/v3/upload/{server}/{mediaId}` (a `direct` part: `POST /_matrix/media/v3/upload`, recording the URI the server allocated; an outcome-unknown repeat may orphan one media object, the event references exactly one URI per part) with known `Content-Length`, progress into `outgoing.progress` (coarse: at the start and end of each file; live progress stays on the transfer board under `TransferID.outgoing`, which the window's echo follows, CR-W7-7, CR-W13-162), inactivity timeouts only; `M_CANNOT_OVERWRITE_MEDIA` on Fabric's own ID means done. An expired media ID (its `unused_expires_at` passed on the homeserver's clock, checked before any byte is sent, or `404 M_NOT_FOUND` on the `PUT`, `content-repo.yaml`) gets a new ID from `createMedia` once, the thumbnail's too (re-created, not skipped); a replacement that expires as well fails the file with `M_NOT_FOUND` (and leaves the thumbnail out) unless the user's Try Again came since, so a server that lets every ID expire never makes the send loop (CR-W7-26). Encrypted room: the staged ciphertext as-is, and the event carries its `EncryptedFile` (`file`, `thumbnail_file`) with the `mxc`. Unencrypted room: the temporary plaintext of `decryptForUpload`. A thumbnail failure never changes the msgtype; the event is sent without `thumbnail_info` (C91). |
| then | | `encrypt`/`freeze`, `transmit`, `record` as 12.4. |

`OutgoingMediaReader.stagedFile(for: MxcUri)` returns
`Knowledge<StagedCiphertext>`, so ES's media repository imports a sent file's
ciphertext into its cache without a plaintext copy (16).

The target room is captured in the command at creation, never read from
navigation state (C33). Cancel at any step deletes the intent and the
`outgoing` row in one transaction; the staged files go after that commit, in
the next pass of `StagedMediaSweep`, an owner loop (`StagedMediaSweepLoop`)
that runs after the lease's first import pass and after every change to the
outgoing work; it sleeps on a clock only while a file nothing claimed yet (or a
partial one) is younger than an hour, until the first of them is that old, so
an idle account with nothing to age leaves no timer. It judges only the staging writer's names (32
hexadecimal digits, and `.<name>.partial`); every pass sets the modification
date of each file a live send, room photo or hold refers to to the start of
1970, so a file with that mark and no live reference had its send end
(cancelled, dismissed, a hold whose window ended) and goes at once, in this
process or after a kill at the next launch. A file without the mark was never
seen referred to (its command may still be on its way from the preparer or
the agent's file intake to the inbox): it goes only once it is an hour old and
the inbox holds no command, and its key never reached the store. A partial
file goes once it is an hour old.

### 12.6 Reconciliation

When an event is stored (any source) whose event ID matches an
`outgoing.event_nid`, or whose `unsigned.transaction_id` matches an
`outgoing.txn_id` (D10), the same transaction deletes the `outgoing` row and
writes `event_txn`. Event ID first, transaction ID second, from sync,
pagination, context or fetch alike. Presentation keeps the item's identity
(7.7). An outgoing relation's provisional contribution (8.1) is replaced by
the real relation row in the same transaction (relations mode 2). A
redaction's own row is reconciled the same way in the transaction that
stores the redaction event and redacts its target (8.7), so the target's
pending redaction (12.7) ends in the commit that shows it redacted.

### 12.7 Editing and cancelling queued items

The dividing line is persisted, never in memory (attack R2-INTEGRITY-09):
whether frozen request bytes exist (`encrypt`/`freeze` committed). Whether a
`transmit` attempt reached the server is unknowable after a crash, restart or
handover, so frozen bytes always count as possibly delivered under their
transaction ID, and nothing ever rewrites them.

| Action on an item | No frozen bytes yet (queued, waiting for prerequisites or shares, offline) | Bytes frozen (sending, or `sent`) |
|-------------------|----------------------------------------------------------------------------|-----------------------------------|
| Edit | The payload's content is rewritten in place; no `m.replace` is sent. | A new `m.replace` intent with a `mustSucceedFirst` dependency on the original; the echo shows the edit at once through the provisional relation (8.1). |
| Redact | The intent is cancelled and its `outgoing` row deleted. | `sync.redact` targeting the event ID, with a `mustSucceedFirst` dependency on the original's `record`. |
| Cancel | Deleted, and a step running for it is stopped (backbone 4.4): an upload on the wire is closed. When a file of it already reached the server or may have, the row stays as `withdrawn` (below). | Offered as "delete" with confirmation: the original completes with its frozen bytes, then is redacted. |

**Cancelling an upload (row C1).** Cancel Upload sends `sync.cancelOutgoing`;
`QueueEditing.cancel` deletes the intent in the import transaction and the
engine closes the running upload. What the server keeps follows the moment
(`LeftUploads`): before the first body byte or with part of the body still to
go, nothing but the empty media ID `create` reserved, which expires unused (a
body cut on the way never completes, so the server stores nothing); after the
whole body was handed to the connection and before the answer
(`TransferSender.bodyStanding` reads `wholeBodySent` from the transfer board),
possibly the file; after the answer, the file (for an encrypted room its
ciphertext, whose key only the never-sent event carried); with only the
thumbnail up, the thumbnail. The content repository has no endpoint a client
may delete media with, so in those cases the row stays `withdrawn(LeftUpload)`
and the window shows the notice the owner worded ("“report.pdf” was already
uploaded when you cancelled.", "may already have been uploaded", "A preview of
…") with Dismiss, which cancels the row alone. Delete Message on a send that
failed for good after its files went up keeps the same notice. The user's own
leave withdraws the room's media items still queued, waiting or uploading the
same way (`MembershipHandler`), so the leave never waits behind their uploads.
The reading of `bodyStanding` and the close are a few milliseconds apart: a
body whose last bytes leave in between is reported in time.

**Pending redactions (CR-W12-76, CR-W14-20).** Each stored event that a
`sync.redact` still queued or sending targets carries that redaction, read by
`OutgoingRedactions.pending(in:account:in:)` from the redaction's own
`outgoing` row (kind `redaction`, a stored event as target) in the reader's
snapshot: `queued` while its phase is `queued` (offline, or behind the room's
earlier items: `RedactKind.prepare` is a `.freezesRequest` step, so it runs only
when the `PUT` can go out at once) and `sending` from the moment `prepare`
wrote `sending` until sync places the redaction (the `sent` phase included);
an `unsend` when the account sent the target, a `removal` otherwise; with the
reason the redaction states. It is not an `OutgoingPhase` of the target. It
ends in the commit that places the redaction (12.6), that cancels it
(`CancelOutgoingCommand` deletes the row while `prepare` has not run), or that
fails it: a refusal (for example `403 M_FORBIDDEN` after the power levels
changed), a `roomSend` give-up or a local fault makes `RedactKind.failing`
write the row's phase `failed` with the reason and hand the intent back as
handled (`FailureHandling.handledByOwner`), so the intent is removed like a
cancelled one and the room's later sends proceed. The failed row is the
refusal `OutgoingRedactions.refusals(in:account:in:)` reads for the window's
alert ("This message couldn't be removed." or "This message couldn't be
unsent.", with the reason `SendFailure` names) until the user dismisses it
(`CancelOutgoingCommand`, which deletes it); it counts in neither the room's
send queue nor the not-sent list (12.3).

**Reactions (CR-W12-77).** Taking back a reaction redacts its annotation
event; taking back one still queued is a `RedactCommand` naming its pending
item, which cancels it while no bytes are frozen (its provisional
contribution leaves the target's aggregate in the import transaction) and
otherwise redacts it once sent. `RoomActions.toggleReaction` decides between
adding and taking back from the target's groups (8.4) read in one snapshot,
together with this process's submissions and the inbox, so a second click
before the first reaction was imported still sees it.

### 12.8 Echo latency

Submit renders the echo from the in-memory submission in the same frame
(backbone 4.2), then writes the command to `inbox.sqlite` through
`InboxWriter`, a separate power-safe database, so the echo waits neither for a
sync transaction nor for a full flush (attack R1-P7). `OutgoingRepository` merges
the in-memory submissions of this process, inbox rows not yet imported and
`outgoing` rows by `TransactionId`. Reported target: submit to echo visible p95
16 ms under parallel disk load (backbone 9.1; ES-B6's report). BB-A23's count
protects it: the echo is published while the submission's commit is held, with no
sync before it (`SendEchoMechanismTests`, CR-W13-141).

### 12.9 Sends from the agent

The agent never calls send endpoints for user actions from a process that
does not own the account: a notification quick reply is a command written to
the inbox with full context (room, thread root, reply target), which the
current owner imports and sends in queue order (sending mode 13). When the
agent itself owns the account, it imports and sends like the app.

---

## 13. Shared server documents

### 13.1 Documents

```swift
/// A server document edited by whole-value writes, serialised by its own lane (backbone `LaneKey.sharedDocument`).
package enum SharedDocumentKey: Sendable, Hashable {
    /// Global account data of one type (m.direct, m.ignored_user_list, m.recent_emoji, m.invite_permission_config, ...).
    case globalAccountData(EventType)
    /// Room account data of one type (m.marked_unread, m.fully_read is a marker, not a document).
    case roomAccountData(RoomId, EventType)
    /// One state event (m.room.power_levels, m.room.pinned_events, m.room.server_acl, m.space.child per child, ...).
    case state(RoomId, EventType, StateKey)
    /// One push rule (per-rule endpoints).
    case pushRule(PushRuleKind, PushRuleId)
    /// One room tag set (per-tag endpoints, serialised per room).
    case roomTags(RoomId)
}
```

A guest account edits only `.state` documents (its `GET` and `PUT` of room
state are on the module's list); every other key is not offered to a guest
(9.10, ES 1.4.7).

### 13.2 Algorithm (Law 16)

`sync.sharedDocumentEdit(key, patch)` where `patch` is a typed operation
(`DirectPatch.add(user, room)`, `PowerLevelPatch.setUser(user, level)`,
`IgnorePatch.add(user)`, `PinnedPatch.pin(event)`, ...), never a whole value:

| Step | Placement | Action |
|------|-----------|--------|
| `fetchLatest` | remote, idempotent | `GET` the document (`/user/{u}/account_data/{type}`, `/rooms/{r}/state/{type}/{key}`, `/pushrules/global/{kind}/{id}`, `/user/{u}/rooms/{r}/tags`); 404 = confirmed absent (empty base). Failure: retry; never fall back to the synced copy (C22, M5). |
| `merge` | local | Decode the base leniently per entry; apply the patch minimally; keep every unknown key and malformed entry verbatim; if the patch must modify an entry that cannot be decoded (for example the user's `m.direct` value is not an array), park `documentNeedsAttention(key)` (section 22, row 22.4) with "replace this entry" and "cancel" actions. If the patch carries a precondition (13.3) that does not hold against the fetched latest copy, end the edit's step with the typed outcome `preconditionFailed(latest)` (below), without a PUT. Freeze the exact bytes to PUT. |
| `put` | remote | `PUT` the frozen bytes, once. The kind's `resumption(of: .put)` is `.rebaseFrom(.fetchLatest)` (backbone 4.3): any failure of this request (outcome unknown, connectivity, 5xx, 429), and any resume after a restart or handover, goes back to `fetchLatest` and `merge` instead of resending, because the frozen bytes are valid only against the base they were merged with (attack R1-IC-07). |
| `verify` | remote, `readBack` | `GET` again; if the patch's effect is present (independently of other concurrent changes), `succeeded`; if absent (another device overwrote it between our GET and PUT), back to `merge` with the new base, at most 5 rounds, then `failed(.concurrentEditing)` shown to the user. After a rebase, `fetchLatest` that already shows the patch's effect (our lost-response PUT landed) goes straight to `succeeded` without a PUT. |

So a document is only ever written as "latest copy plus our patch": a PUT
whose response was lost two hours ago is never replayed over the phone's edit
made in between, for `m.direct`, power levels (a stale resend would revert
another admin's demotion), server ACLs, pinned events, push rules and EI's
secret-storage documents alike (BB-A27).

Patch outcomes are typed. Besides success and the parks above, a patch whose
precondition does not hold against the fetched latest copy (a compare-and-set
`switchDefault(expected:to:)`, `advanceMarker`, `clearKey`, 13.3) ends the
edit's step with `preconditionFailed(latest)`, carrying the latest copy, to
the owning kind. It never parks, because only the owning kind knows what a
failed precondition means (EI turns it into `concurrentRecoveryKeyChange`,
`recoveryCreatedElsewhere` or a store retirement, EI 1.7, 1.28). The editor's
`fetchLatest`, `merge`, `put` and `verify` sub-steps are reusable inside EI's
identity-operation kind (EI 1.28): there the identity-operation kind's own
`resumption` decides where a failed `put` resumes (for example
`.rebaseFrom(check)` back to a precondition step), not the editor's
`.rebaseFrom(.fetchLatest)` (round 2: R2-INTEGRITY-10, R2-NOTIFICATIONS-07).

The synced copy is updated by sync as usual; a local echo of the patch is kept
in `shared_document_pending(key, intent_id, patch)` and overlaid by
repositories until the intent ends, so the settings UI shows the pending value
and a sync of an older value does not clobber the user's in-progress edit
(C50, element-web#6019).

The kind deletes a succeeded row, as a cancel does, so a caller that follows
an edit to its end cannot read the outcome from the row (CR-W12-100). The echo
tells them apart: it is written with the intent at import and deleted only
when the kind settles the intent, in the transaction that records `verify`'s
read-back of the effect (`SharedDocumentPending.holdsEcho`), while a cancel or
a dismissal deletes the intent alone. An edit gone with its echo still stored
was withdrawn; one known to have been imported (a read found it, its
`imported_command` tombstone is stored, `IntentRecords.wasImported`, or a
command recorded after it was imported) and gone with its echo succeeded, as a
failure the kind settles keeps its failed row. An edit known to be imported by
neither (its tombstone pruned by a later import pass before any read) ends
once the server's echo arrives: the newest event of the document that a sync
response delivered (`first_arrival` `liveSync` or `catchUpSync`) and a commit
after the edit's recording first stored shows its effect (`StateEchoes`, read
from the stored events; among them the latest commit's, and within a commit the
last stored). The room's synced state is never read for this: before the edit
runs it may already show the effect (an older copy lacking what the edit
removes), and a server that computes `state_after` from a state older than its
timeline may never take the echo into it. Nor is an event that pagination,
`/context`, a fetch by ID, a server search or a gap fill stores after the
recording: event NIDs are handed out when an event ID is first seen, so such an
event of the document, older than the one stored before the edit, may be the
newest by NID, and for an edit whose effect is an absence (an unblock, a
cleared main address, a removed space child) it would show the effect while the
edit is still queued.

### 13.3 Merge rules

| Document | Patch operations | Rule |
|----------|------------------|------|
| `m.direct` | add(user, room), remove(user, room) | Arrays per user key; other keys and invalid entries verbatim; adding to a missing key creates `[room]`. |
| `m.ignored_user_list` | add(user), remove(user) | `ignored_users` object keys; unknown top-level keys kept; an add of a listed user keeps that user's object as it is (another client's members in it included), and an absent document becomes `{"ignored_users": {user: {}}}` (the schema requires the map) (CR-W12-80). Written by Block and Unblock (`IgnoredUsersBackend`, CR-W12-83). |
| `m.room.power_levels` | setUser, setEvent, setDefault, setNotification | Integers written as integers (v10+) or kept in their original representation for untouched entries; creators (v12) never written into `users`. `RoomPermissions` (9.7) builds every edit with the creators of the create event and judges the levels it would make by `RoomCapabilities.powerLevelChange(to:)` before queueing (CR-W12-94). |
| `m.room.pinned_events` | pin, unpin, move | Order preserved; unknown entries kept. |
| `m.room.image_pack` (one pack per state key) | create(description), describe(field), addImage(shortcode, image), renameImage(from, to), removeImage(shortcode), delete | Every member the patch does not name is kept verbatim: the other images in their order, each image's and the pack's unknown keys. A pack exists when its content has `images`; `{}` is a deleted pack. `create` needs no pack under the key (a deleted one's key is reused only by the merge, never chosen by the editor); `describe`, `addImage` and `renameImage` need the pack; `addImage` and `renameImage` need a free shortcode and `renameImage` the old one, keeping the image's position; otherwise `preconditionFailed(latest)`. `delete` writes `{}`. Shortcodes the patch writes follow `image_packs.md`'s grammar (`ImagePackShortcode`); the editor (`ImagePackEditor`) checks grammar, uniqueness and the power to send the event first (CR-W12-82). |
| `m.room.server_acl` | add/remove allow, add/remove deny, setAllowIPLiterals | Lists de-duplicated by exact string; `setAllowIPLiterals` leaves both lists untouched; unknown keys kept; a room without an ACL starts from `allow ["*"]`. Every edit carries the account's own server (`ServerACLGuard`): a result that would not permit it (an empty `allow`, a `deny` matching it, an `allow` that no longer matches it, judged by `ServerACLDisplay.permits`) is `preconditionFailed(latest)`, and `ServerACLEditing` refuses the same before queueing, with an account below the event's state level (CR-W12-96). |
| `m.room.canonical_alias` | setMain(alias), clearMain, addAlternative(alias), removeAlternative(alias) | `alias` and `alt_aliases`; unknown keys and the order of untouched alternatives kept; `setMain` removes the alias from the alternatives and `addAlternative` of the main address adds nothing, so one alias is never both; `removeAlternative` removes every copy. The backend resolves a newly named alias first and refuses one that does not point at the room (CR-W12-95). |
| `m.space.child` | set(via, order, suggested), remove | One document per child state key; removal writes empty content; `set` keeps unknown keys and writes `suggested` only when true or already present. Written by `SpacePlacement` (CR-W12-90). |
| `m.space.parent` | set(via, canonical), remove | One document per parent state key in the child room; unknown keys kept; `canonical: true` written only when set, an existing `canonical` removed otherwise; removal writes empty content (CR-W12-90). |
| Push rules | enable, disable, setActions, add, delete | Per-rule endpoints; ordering via `before`/`after` query parameters; read-back verifies placement. |
| `m.recent_emoji` | used(emoji) | Move to front, increment count, cap at 100 by dropping from the end (recent_emoji.md); every element that does not conform to the schema (not an object, `emoji` not a string, `total` not a JSON number that is non-negative and below 2^53: integer, fraction and exponent texts such as `19.0`, `1e2` and `1.5` all conform, a value that rounds to 2^53 does not; `RecentEmojiTotal`) is dropped, as the spec asks, and an entry of the used emoji that does not conform starts again at 1; elements with an emoji Fabric does not recognise stay, and every element the use does not touch keeps its exact number text. The increment adds one to the value: an integral total (`19`, `19.0`, `1e2`) is written as integer text (`20`, `101`), a fractional one as the shortest decimal text of its value plus one, and 2^53 - 1 stays 2^53 - 1 (CR-W12-80). The picker's orders (`RecentEmojiOrder`) hide exactly the elements this rule drops, judged one by one, so an entry with a `total` of 0 (which the schema allows) is shown, last in the frequency order. |
| `m.invite_permission_config` | setDefaultAction(block or none) | Writes the spec's shape; unknown keys kept. |
| `m.image_pack.rooms` (image packs) | enable(room, stateKey), disable | Nested objects kept: an enabled pack's reserved bottom-level object stays as it is, other packs and rooms and unknown keys are kept, and a room whose map a disable empties is removed. A disable needs no resolved pack, so a reference to a room the user left or a deleted pack can always be removed (`ImagePackPreferences`, CR-W12-81). |
| room tags | add(tag, order), remove(tag) | Per-tag endpoints `PUT`/`DELETE`; read-back via `GET .../tags`. A tag name over the spec's 255 bytes is refused when the edit is keyed (`KeyedDocumentEdit` throws `IdentifierError.tooLong`), before any command carries it; a new user tag is named `u.<display name>` through `UserTagName`, which refuses an empty name and one over the limit (`tags.md`; 10.5 for the namespaces, CR-W3-15). |
| `m.secret_storage.key.<id>` | describeKey(id, description), clearKey(id) | `describeKey` is create-only: latest equal to the description succeeds without a PUT; a different description under the ID parks `documentNeedsAttention`. `clearKey` writes `{}` only when the latest equals what this operation wrote; latest already `{}` or absent succeeds without a PUT; anything else is `preconditionFailed(latest)`. |
| Secret documents (`m.cross_signing.master`, `.self_signing`, `.user_signing`, `m.megolm_backup.v1`, any other secret) | addEncryption(keyId, ciphertext), removeEncryption(keyIds) | Touch only the named entries of the `encrypted` map; every other key ID and every unknown field is kept verbatim; never a whole-document replace (R2-NOTIFICATIONS-07, R2-NOTIFICATIONS-08). `addEncryption(keyId, ciphertext)` on a key ID that already has an entry overwrites only that entry. One patch may combine both operations (EI 1.28 step 12, the backup carried forward under N; EI 1.27 `resetBackup` step 4, the new backup key under the default key with the stale set removed). |
| `m.secret_storage.default_key` | switchDefault(to:), switchDefault(expected:, to:) | `switchDefault(to:)` writes `to` (latest == `to` succeeds without a PUT). The compare-and-set form: latest == `expected` writes `to`; latest == `to` succeeds without a PUT; anything else is `preconditionFailed(latest)`. `expected: none` means the document is absent or has no `key` (EI 1.28 `setupRecovery`). |
| `app.fabric.rollback_marker.<device_id>` | advanceMarker(storeId, watermark) | Precondition: latest absent, or the same `store_id` and its watermark ≤ the new one; then writes `{store_id, watermark, v: 1}`, keeping unknown fields; else `preconditionFailed(latest)`, which EI maps to a store retirement (EI 1.7). |
| `m.key_backup` | set(enabled) | Writes `enabled` as a boolean; unknown keys kept (EI 1.27). |
| `m.identity_server` | use(url), disable | Writes `base_url` as the chosen `https` URL text or `null`; other keys kept. Written only for the user's answer to the identity question or a choice in Settings, never for a default (EI 1.37; spec "Clients SHOULD NOT update the account data with the default identity server"). |
| `m.accepted_terms` | accept(urls) | Appends each URL `accepted` lacks, in order, once; earlier URLs and other keys kept; an `accepted` that is not an array parks `documentNeedsAttention` (EI 1.37). |
| `app.fabric.activity_lines`, global and per room (DESIGN 3.8.8; `ActivityLinesRule`, read by `ActivityLineChoices` with the pending edits overlaid) | global: set(kind, show or hide); room: setKinds([kind: always show, always hide or none]), one edit for the conversation sheet's Save Changes | `{"v": 1, "kinds": {…}}`; the patch touches only the kinds it names, a kind set to none is removed, and every key it does not name (a kind a newer build added, an unknown top-level key) is kept verbatim. An absent document, or one that is not an object, reads as every kind following its default (global: show; room: Settings'); a patch onto one that is not an object parks `documentNeedsAttention` with "replace this entry". A `v` above 1 is a newer build's: it reads as absent and the edit is refused before it is queued (`preconditionFailed(latest)` if it appears between queueing and `merge`). Not offered to a guest (13.1). Synced like any account data (the `account_data` table stores every type's exact bytes; the live sync filter does not narrow account data), so no store version changes. The two new `SharedDocumentEdit` cases change the shared-document kind's payload, which backbone 4.2 says bumps its `payload_version` with the decoder of version 1 kept, so an older agent leaves such an edit waiting instead of failing it. A refused edit of these documents is removed from its lane by the window once it read the refusal (`ActivityLinesBackend.follow`, `FailedIntentDismissal`, C54), so the next choice goes out. |

---

## 14. Search

### 14.1 Model

One search model (SEARCH-08): the local index covers every stored event of
every room, encrypted or not, and answers first; for unencrypted rooms whose
stored history does not reach the room start, the server is searched by itself
when results open and when the person scrolls past the last local hit, never
while typing (`POST /search`, 14.9; search spec C2, open choice O3, decided
2026-11-16). Results are merged by event ID, labelled by source, ranked
together, rendered by the normal timeline row renderer, and carry coverage per
room.

What a query means is the search spec of 2026-11-16
(`docs/research/search-spec-proposal.md`, the owner's order on search, the
lead's decisions on its open choices): M1 to M26 what a term matches, Q1 to
Q17 the query language, R1 to R12 the order, C1 to C9 coverage, P1 to P5
speed and freshness, T1 to T9 typing mistakes, V1 to V5 privacy at rest.
DESIGN.md 3.6.8 is the window being built over it (3.6.1 to 3.6.7 are the window drawn today). The engine chosen on 2026-11-16 keeps search in its own database sealed page by page (`docs/research/search-engine-options.md` 4.1, 4.3); a copy of that file shows only its size, which makes privacy at rest better than today's blind index (V1 to V5). 14.5 states what changes for the query;
how the index stores what those statements need (14.3, 14.4) is rewritten by
the engine work, and until then 14.3 describes the index as built.

### 14.2 What is indexed

For each placed or unplaced stored event of type `m.room.message` (all
msgtypes), `m.sticker`, `m.poll.start` (question and answers), `m.room.encrypted`
once decrypted to one of these: the effective content's plain text
(FabricRichText projection of `formatted_body` or `body`, reply fallback
stripped), plus `filename` for files. Edits replace the original's indexed
text (latest valid edit, 8.3); the edit events themselves are not indexed.
Redacted events, state events and malformed events are not indexed
(malformed ones count as `unindexable` in coverage). An `m.server_notice`
message is indexed like any other message, and its document records that it is
one (`search_doc.kind`, `SearchDocumentKind.serverNotice`; module `search` v2),
set by the one classification apply, rebuild, back-fill and the digest share. The
query hides such a document in any room whose stored `m.tag` lacks
`m.server_notice` (9.9; `ServerNoticeRule`, FabricProtocol, the rule
`ServerNoticeRoom` reads too), before it takes a place on the page, and so does
the server-result listing (14.9). The index holds the text and the query reads
the tag, so tagging or untagging a room changes its results with no
re-indexing, and no `m.tag` write (a favourite toggled) re-examines history
(CR-W6-15, amending CR-W7-15 (2)). The step from `search` v1 adds the column,
every document taking `message`, and requests the message index's rebuild,
which classifies every stored event again.

### 14.3 Blind tokens

Message text never reaches disk as plaintext tokens: decrypted payloads are
sealed (2.4), and an index of plaintext terms would undo that. Fabric
tokenises in Swift and stores keyed hashes; FTS5 stores and intersects them.

| Stage | Rule |
|-------|------|
| Normalise | NFKC, then `folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)` (D17, locale-independent), whitespace runs collapsed to one space. |
| Word tokens | Maximal runs of Unicode scalars of general category L*, N*, M*, Co (the `unicode61` definition); each run is one token. |
| Trigrams | Every window of three scalars over the normalised text (including spaces and punctuation, so `c++20`, URLs and `a:b` are searchable as substrings). |
| CJK tokens | For runs of Han, Hiragana, Katakana and Hangul scalars: every scalar (unigram) and every adjacent pair (bigram), so one- and two-character CJK queries work. |
| Hash | `HMAC-SHA256(searchKey, kindTag ‖ token)` truncated to 6 bytes, encoded in 10 lowercase base32 characters (`a-z2-7`, valid `ascii` tokenizer terms); `kindTag` separates words, trigrams, CJK n-grams and room tokens. `searchKey` = `SealingKeyProvider.derivedKey(.searchIndex)` (EI). Tokens per event are de-duplicated before hashing. |
| Room token | Every document also carries one room token, `HMAC-SHA256(searchKey, roomTag ‖ room ID)` truncated and encoded the same way, so a room-scoped query intersects inside FTS5 instead of filtering account-wide candidates (attack R2-PERFORMANCE-05). It reveals nothing `search_doc.room_nid` does not already show. |
| Document key | `search_doc.doc_id` = the event's `origin_server_ts` clamped to `[0, the receiving response's receive time]` and to 46 bits, in milliseconds, shifted left 16 bits, plus a tie counter (the lowest free value for that millisecond, up to 65,535 events per millisecond per account); it is the FTS5 rowid. Rowid order is therefore message-time order whatever the order in which pages were fetched or indexed (attack R2-PERFORMANCE-04: back-filled 2016 pages get small keys, last week's live messages large ones). A forged future timestamp is clamped to its arrival; an edit keeps its original's key; re-indexing reuses the key. This is the only use of `origin_server_ts` in search, listed under Law 14 (18.2). |
| Store | `search_fts(rowid = doc_id, tokens = space-joined hashes)` with `detail=none` (no positions; phrase checks are done by the post-filter). Size about 400 B per event for messages of about 150 tokens (attack X3: 156 MB for 400,000 rows, plus about 10 B for the room token), so about 400 MB per million events; D14's 135 B held only for 60-token rows. |

Collisions (48-bit) and trigram co-occurrence without adjacency only produce
false candidates, which the post-filter (14.5) removes; they never hide a
match. Someone holding the database without the key sees token frequencies
and co-occurrence, not the text.

### 14.4 Index maintenance

| Path | Rule |
|------|------|
| Inline (projection `SearchIndex`, deferredMarks stage) | For each dirty event whose indexable `content_version` differs from `search_doc.content_version`: if the transaction's inline budget remains (64 events and 4 KB of text per event), tokenize, hash, upsert `search_fts` and `search_doc` in the same transaction; otherwise insert `search_pending(overBudget)`. A live batch therefore indexes its messages in its own transaction (C95). |
| Redaction, room forget, eviction | Delete `search_fts` and `search_doc` rows inline, always (cheap, SEARCH-04). |
| Waiting for keys | An undecryptable event gets `search_pending(awaitingPlaintext)`; when EI decrypts it, the `decryption` mark makes the projection index it in the decrypting transaction or mark it `overBudget` (C96). |
| Back-fill job `searchIndex` (`appOnly`) | Drains `search_pending` in chunks of 200 events (`SearchIndexChunk.standard`; a test composes a smaller chunk so a small corpus spans several): reads plaintext (EI reader) and effective content in a snapshot, tokenises and hashes off the writer (`@concurrent`), commits rows whose `content_version` is unchanged (stale ones are left for the next chunk, backbone 6.3). |
| Coverage | `search_coverage` counters are updated in the same transactions (indexed, pending, undecryptable, unindexable, `reaches_start` from the room's top item: gap, `roomStart` or `visibilityLimit`). |
| FTS merge | `INSERT INTO search_fts(search_fts, rank) VALUES ('merge', 500)` as a compaction chunk when idle (16); automerge stays on. |

### 14.5 Queries

#### 14.5.0 What a query means (search spec, 2026-11-16)

These rules replace the "Parse", "Plan" and "Post-filter" rows of the table
below where they differ, and the order those rows give. The table describes
the code as built until the engine work rewrites it.

| Stage | Rule |
|-------|------|
| Parse | One parser (`Sources/FabricSearch/Language`) reads the text by the grammar of Q1 to Q8: clauses separated by spaces are ANDed, uppercase `OR` between two clauses ORs them, `-` excludes, `"…"` is a phrase, `term*` a prefix of three scalars or more (one in CJK), and `name:value` a modifier of Q10 to Q13's table (`from:`, `in:`, `with:`, `mentions:`, `before:`, `after:`, `on:`, `during:`, `has:`, `hasmy:`, `is:thread`, `is:dm`, `type:`). An unknown modifier is text (Q4); parsing never fails (Q6); an unresolved value yields no results and is reported, never dropped. Nothing becomes FTS syntax (Q7, SEARCH-03, kept). The window, the engine and `search_messages` (AA 15.17) share this parser. |
| Words | Text and terms are cut by Unicode word boundaries after today's normalisation (M1); compounds and their parts (M2, M10, M11; letters and digits stay together), numbers with and without group separators (M3), links (M4), mention pills by shown name and user ID (M5), emoji ignoring skin tone (M6). CJK by character sequence (M20), Korean by a word's beginning (M22), Thai and its neighbours by dictionary breaking (M23). |
| Match | A term matches the same word (M9), another form of it, the form given by the system's tagger, which chooses the language itself (M12, M13; the language recogniser does not run per message; derived words do not), a whole part of a compound (M11), a beginning only with `*` (M15) or, in the suggestions only, for the last term being typed (M16, open choice O1). Another form matches when the term as written or its form equals the message word as written or its form, never form against form only; a word with no form is matched as written; forms come from the system's data for English, German, French, Spanish, Italian and Turkish, asked per language at run time (`docs/research/search-word-forms-apple.md`). Never the inside of a word: `search` never matches "research" (M9). One or two letters match whole words only (M17, M24). Accents and case never decide a match (M18, M19). The old substring post-filter ("every term as a substring") is retired: a candidate is verified against these rules on its unsealed text. |
| Filters | Modifiers are applied on the index where it can (the room token for `in:`, 14.3) and otherwise on each candidate's stored facts: sender, time (the document key's clamped time, 14.3), thread relation, `m.mentions` and pills, msgtype, annotations, pins, DM membership. `before:` and `after:` leave out the day given (Q12, O2). |
| Order | Three sorts (R1): Most Relevant (the default, inside one conversation too, O4), Newest, Oldest; all three list the same messages (R2). Most Relevant follows R4 to R9 and starts from R10's weights; the target is to rank every match, and ranking only the newest N is allowed only on the engine's measured numbers, stated in coverage (R11, O9). Closeness (R5) comes from the positions stored in the sealed search file, not from opening message texts at query time (V2). |
| Corrections | A term of five or more letters that finds nothing may be corrected to a word of this account's own index within one or two edits (T1, T2); the page says so (T4, T5). The word list is the search index's own, inside the sealed search file (V3). |
| Freshness | A message is findable in the transaction that makes it visible; an edit by its new text and not its old; a redaction removes it in its own transaction; a late decryption indexes it then (P5, kept from 14.4). |
| Speed | The first page of 30 ranked hits within 100 ms at a million messages, suggestions within 50 ms, proven by counted statement steps (P1, P2, 17). |

```swift
/// One search request; results apply only if `sequence` is still the newest for its view (SEARCH-05). As built
/// today (the interim of 2026-11-16, until the engine of 14.5.0): results come in two groups ("Order" below),
/// whole-word hits, then word-beginning hits, each newest message first (14.3 document key). `detail=none` keeps no
/// term frequencies, so FTS5's `bm25()` is 0.0 for every row (D23) and there is no finer relevance order. The
/// query's meaning since then is 14.5.0.
package struct SearchQuery: Sendable, Equatable {
    /// The user's text, never interpreted as FTS syntax.
    package let text: UserText
    /// Rooms in scope.
    package let scope: SearchScope
    /// Monotonic per view.
    package let sequence: UInt64
}

/// A page of results with per-room coverage.
package struct SearchPage: Sendable {
    /// Hits in order.
    package let hits: [SearchHit]
    /// For each room searched, what the local index covers.
    package let coverage: [RoomId: SearchCoverage]
    /// Whether more results exist.
    package let continuation: SearchContinuation
    /// Candidate batches, candidates examined and statement steps of the page (`SearchPageWork`, CR-W13-51): tests
    /// compare them across index sizes (17); nothing decides on them.
    package let work: SearchPageWork
}

/// Paging state of a search.
package enum SearchContinuation: Sendable, Equatable {
    /// Another page can be requested with this cursor.
    case more(SearchCursor)
    /// No further local results.
    case end
}

/// Coverage of one room (backbone 5.5 "Search coverage"); all parts can hold at once.
package struct SearchCoverage: Sendable, Equatable {
    /// How far stored history reaches.
    package let history: HistoryReach
    /// Stored events still undecryptable, so not searchable yet.
    package let waitingForKeys: Int
    /// Stored events queued for indexing.
    package let indexing: Int
    /// Stored events that cannot be indexed (malformed, no text).
    package let unindexable: Int
}

/// How far a room's stored history reaches.
package enum HistoryReach: Sendable, Equatable {
    /// Gaps remain or the start was never reached.
    case gapsRemain
    /// The room start is stored.
    case reachesRoomStart
    /// History is stored back to the user's visibility limit.
    case reachesVisibilityLimit
}
```

How far back a room is searched (search spec C4, C6) is read apart from the counters, in a snapshot, by
`SearchedHistoryReading.of(rooms, in:)` (FabricSearch, `Index/SearchedHistory.swift`): `all(.roomStart)` or
`all(.visibilityLimit)` when the main timeline has no gap and that boundary is on top; `back(to:)` the origin time of
the first event above the newest gap of the main timeline, since search covers exactly the stored events and nothing
between that event and the live end is missing; `notDownloaded(back:)` the same instant when the oldest event the main
timeline holds arrived by `/sync` (`event.first_arrival` 1 to 3: live, catch-up, the sign-in snapshot), so nothing older
was ever paged in (spec C4's "History not downloaded"); `nothing` when no event lies above the newest gap or the room
has no main timeline. Four index seeks per room (the main sequence, its newest gap through `timeline_gap_sequence` and
`timeline_item_gap`, the first event item above it and the sequence's oldest event item, both by the item's primary
key), whatever the room's history; the joins are `CROSS JOIN` because SQLite's own plan walked every item above the
gap.

The history fetch (FabricRuntime `HistoryFetch`, `HistoryFetchLoop`; `docs/research/search-coverage.md` 2.2) is on in
every production build (`HistoryFetchChoice.shipped`, the owner's order of 2026-11-22, read once at launch into
`RuntimeEnvironment.historyFetch`); a suite bundle and a test's environment keep it off (`HistoryFetchChoice.suiteDefault`)
unless they turn it on (a suite bundle reads `FABRIC_SUITE_HISTORY_FETCH`), and with it off the app's owner starts no
fetch task and no timer. On,
it pages every joined room's main timeline back to its start or visibility limit, in the app only, through the lease's own
`PaginationController` (`PaginationDemand.historyFetch(room)`: one page of 250 events into the newest gap of main at
request priority `maintenance`, purpose `searchBackfill`), so each page is placed, decrypted and indexed as a scroll's
page is. It keeps nothing on disk: its plan is the stored gaps (`HistoryFetchCandidates`: joined rooms whose newest main gap
is neither `unavailable` nor left by eviction, whose events were stored once and stay searchable through `search_kept`),
so it resumes after a quit or a crash at the next uncommitted page. Order (`HistoryFetchOrder`, the owner's of
2026-11-22: newest first): rooms asked for first (Retry, a gap on screen); then every room of which only what `/sync`
brought is stored gets its newest page before any room gets an older one (the room opened most recently first, then
direct rooms, then the latest activity); then older pages newest first across rooms (the room whose history with
nothing missing reaches the newest point in time next). Spaces are left out. Up to three pages in flight at once, each of
another room (`HistoryFetch.inFlightLimit`; the pagination class's fourth slot stays free, and its priority order serves
the window's `visible` pages first); it does not wait for the app's other requests. At most ten page starts a second on
mains, five on battery or an unknown source, none in Low Power Mode or on a battery below half (`HistoryFetchPace`; the
app's reading, `SystemHistoryFetchPower`, knows only Low Power Mode until a target may import IOKit, so it runs at five a
second), none below 5 GB free on the account's volume (`HistoryFetch.diskFloor`, `SystemHistoryFetchDisk`); on a limited
connection (Low Data Mode or an expensive path such as a phone's hotspot, read from the process's one path monitor,
`WorkspaceSystemEvents.cost()`) one page at a time and only the recent tier and rooms asked for, older history paused
(`limitedConnection`); a 429 holds
the page at admission for the server's whole `retry_after` (`RateLimitGate`). A failed page backs its room off 30 s,
doubling to an hour, and after six failures in a row the room waits for the next launch or a Retry. Its live state
(asked rooms, failures, pages in flight, running, paused and why, complete) is the account runtime's `HistorySyncBoard`
(`AccountRuntime.historySync`), which with the store gives `HistorySyncProgress` (`HistorySyncProgressReading`: per room
the messages stored, whether the beginning is reached, how far back it is covered, an estimate of what is left, and done,
in progress with a share, not started or failed). Once no room waits for its recent page, it asks for the whole member
list of every joined room whose list is partial (`sync.loadMembers` through the account's commands, the member list's
own command; most recently active first; at most two live, a room not asked again for two minutes;
`HistoryMemberPlan`), so the people of every conversation are on the device. The loop wakes on every commit and network
recovery (the drain's wakeups) and on every Retry or ask of the board; once no room has a gap it may page, it holds no timer.

The table below is the code as built today: the interim of 2026-11-16 (the owner's two reports fixed with the engine
as it is), which holds until the new engine replaces it with 14.5.0's meaning.

| Stage | Rule |
|-------|------|
| Parse | Split the text into terms on whitespace; a double-quoted span is one phrase term. Nothing from the input becomes FTS syntax: operators, column filters, `*`, `NEAR` and quotes are ordinary characters (SEARCH-03). Each term is normalised like the index and takes a matching (`TermMatching`): *sequence* for a term of Han or Kana only, or of 3 or more scalars holding a script written without spaces (Han, Kana, Thai, Lao, Myanmar, Khmer); *whole words* for a quoted phrase and for another term of 1-2 scalars; *word beginning* for every other term, Hangul of any length included (spec M9, M17, M20, M22). |
| Plan | Two MATCH expressions, one per result group, each the AND of its terms' hashes emitted as double-quoted FTS5 strings (hashes contain no quotes); a scoped query adds `AND (r1 OR ... OR rn)` over the scope's room tokens (one room, a space's rooms, DMs). *Whole-word group*: each term's word hashes (its word runs); a sequence term, or one with no word run, its trigram or CJK hashes. *Word-beginning group*, planned only when a term matches at a word beginning: a term of 3 or more scalars its trigram hashes (at most 16, spread over the term), a 1-2 scalar CJK term its unigram or bigram hash, another 1-2 scalar term its word hashes. |
| Candidates | Per group, `SELECT rowid FROM search_fts WHERE search_fts MATCH ? AND rowid < ? ORDER BY rowid DESC LIMIT 128`, then `search_doc` by primary key for the candidates in that order. Rowid order is message-time order (14.3), so the first verified hits of a group are its newest messages; the room tokens make FTS5 skip other rooms' postings, so a common term in a quiet room touches only that room's documents (D23: the account-wide walk that took 240,000 probes disappears). |
| Post-filter | For candidates in order, unseal `search_doc.text`, normalise, and find every term where its matching allows (`WordMatch`, over scalars): a sequence term anywhere; a whole-word term with a word edge (`ScalarClass.isWord`, the tokenizer's) on both sides; a word-beginning term with one before it (a Han, Kana, Thai, Lao, Myanmar or Khmer scalar before it counts as an edge, "api" in "東京api"). A term that starts or ends with punctuation brings its own edge on that side. The hit's group is *whole words* when every term has a whole occurrence, else *word beginnings*; a candidate is kept only in the group being read. Stop at 30 verified hits per page. Verification costs about 3 µs per candidate. |
| Order | A page reads the whole-word group, then the word-beginning group. A whole occurrence leaves every word of the term as a word token of the document, so the whole-word candidates hold every whole-word hit, and the word-beginning group skips the whole-word hits it meets: no hit is listed twice, none is lost. The cursor names its group and the last key examined there; a page that fills on the first group's last candidate hands on a cursor at the top of the second. Cost against the single group before: a page whose first group fills it costs the same (the seeded first pages of 17 run one batch); otherwise the first group's statements run to its end (a word token's postings, nothing for a word still being typed) and the second group examines the first group's hits again, fewer than 30, as rejects. This order is the interim of the search spec's choice O1 (whole words first, then word beginnings) until the engine has word forms. |
| Render | Hits are event references; presentation renders them with the normal row renderer (decryption and trust state included) and computes highlight ranges from the unsealed text (SEARCH-04) by the post-filter's rule (`SearchMarks`): what is marked is what matched, never a fragment inside another word. |
| Server hits | `SearchMerge` keeps the local order; a hit the server also returned keeps its local place with the server's highlights; a hit only the server's own matching found (a stemmed word, a word that only contains the term, a name or topic change) follows the local hits, newest first, never hidden (14.9). |
| Cancel | Each query runs as a cancellable task on a reader; a newer `sequence` cancels the older one. |

### 14.6 Rooms and people

`room_directory_tri`/`_word` hold each known room's display name, canonical
and alternative aliases, topic, and for DMs and small rooms (up to 10 members)
the members' display names and IDs; `people_tri`/`_word` hold members of
joined rooms and DM partners. Both are maintained by `SearchIndex` from
summary and member changes. Every term matches at a word's beginning in the
word tables (`{name alias members} : "so"*`); a query whose every term is 3 or
more characters of a script without spaces uses the trigram tables (D16). A
room is kept only when every term begins a word of the names a person sees
for it: its name and its aliases' local parts; with neither, its members'
display names and user IDs' local parts, the account's own left out
(`DirectorySearch(account:)`). Never by its topic, by a member of a named room
or by a server's name; the statement reads up to 1,000 ranked candidates for
this rule. A person matches by display name or, anchored at the user ID's
start, its local part (`{user_id} : ^"so"*`), never by the server's name.
(The search spec's M25 also matches topics and members of small named rooms;
the interim leaves them out, the owner's second report; M26.) A syntactically
valid user ID always yields a result through `GET /profile/{userId}`; the
server user directory (`POST /user_directory/search`) results are merged and
labelled (SEARCH-06). The server side is FabricRuntime's `ServerPeopleDirectory`
(CR-W6-9): both reads go through the coordinator, fail at once while offline so
the local people stay on screen, and the profile lookup carries the negative
cache key `.profile(user)`; only `M_NOT_FOUND` means the user does not exist.
`PeopleSearch` lists as the account's own only the local people its
`PeopleContacts` keeps: every one for the window, and for a program only those
sharing a conversation its grant shows (`SharedPeople`, agent access 4.10); the
server's answers are listed whatever the grant.
The invite form's suggestions are the first surface of this search. The window
builds every room and people search of an account from one FabricRuntime
`AccountSearches` (CR-W9-12), so the quick switcher, the search pane, the invite
form and a profile view share the server side and the damage sink of 14.8.
Message search comes from the process's engines instead (`RuntimeEnvironment.search`,
FabricSearch's `Seam/`, `docs/research/search-spec-proposal.md#the-search-engine-contract`): one
`AccountMessageSearch` per account, reporting to the same damage sink, behind
which today's index and the search file both stand. Which one answers is the
choice read at launch by the app and the agent. Settings › Advanced keeps the
choice in the bundle's user defaults. The search file is the default.
A suite bundle's `FABRIC_SUITE_SEARCH_ENGINE` overrides the preference and
is passed to that copy's agent job.
`SearchSeamGuardTests` fails when a source outside the seam and the engines
builds an engine or reads the switch.

The query language's people and conversations (search spec Q10, Q11) are
resolved over these directories by `DirectoryValueResolver`, the
`SearchValueResolver` of `Sources/FabricSearch/Language`. `me` is the account;
a well-formed user ID always that user, named as any room of the store holds
them, left rooms included (`room_member_by_user`), else by its local part; `@local` every person of the people directory with
that local part on any server; a display name every person whose name equals
it after normalisation. `#name:server` is the room with that address, `#name`
every room with an address of that local part; a room ID the room when the
account is in it, invited, knocked or left it; `@person` the direct
conversations with whom the value names; a name every room of that name or
address local part, and a space found alone stands for its joined
conversations (`space_closure`). One answer resolves, several are ambiguous
(the echo for programs gives `ambiguous` with them, `not_found`, `unreadable`),
and a caller's `ConversationVisibility` (a program's access) removes every
conversation it may not see before anything is answered, listed or offered as
a candidate. The same type gives the window its two lists, the people after a
person modifier and the conversations after `in:` (the panel and the results
page's From and In popovers): word beginnings as above, ordered as R12 says (a
name that begins with what was typed, then by use, then alphabetical), from at
most 200 ranked directory rows, then the names a typed word of four letters or
more begins but for one typing mistake from its fourth letter on (spec T7:
a letter added, removed, replaced or two swapped; `TypoQuery` and `NameTypos`,
from one more statement on the words' first three letters, at most 200 rows,
under the same access); with nothing typed, the most used ones, then the rest
alphabetically. Use comes from `SearchUseHistory` (the last ten
openings of each item, weighed by `SearchFrecency`); until the new search store
keeps openings, `NoSearchUse` answers that nothing was opened. A resolution
that cannot read the directories answers `.lookupFailed` (the echo's
`lookup_failed`), never `.notFound`, directory damage first reported to the
sink of 14.8. People follow the caller's visibility as
`search_people` follows a grant (agent access 4.10): by name, by local part and
in the lists only people joined or invited in a conversation the caller may
see; a well-formed user ID always resolves, named by its local part unless the
person is seen in such a conversation, so an ID known only from hidden
conversations reads like an unknown one; `@person` answers only the direct
conversations the caller may see. A conversation this Mac left is reached by its room ID and not by
its address: the room directory holds joined, invited and knocked rooms only.

### 14.7 Back-fill for coverage

For rooms the user searched whose coverage is `gapsRemain`, FabricSearch writes
`job_mark(job = searchBackfill, item = room)` (1.3); FabricSync's `gapPrefetch`
job turns each mark into `PaginationDemand.searchBackfill(room)`, newest gaps
first, under the `maintenance` profile, and each page is indexed inline by the
projection. Back-fill is `appOnly`; the agent never paginates for search.

### 14.8 Integrity and rebuild

FTS5's `'integrity-check'` cannot run on a `query_only` reader and holds the
write lock for about a second per 400,000 rows (attack X3), so it is never a
scheduled job chunk. Instead the `searchVerification` job (`appOnly`, app idle
for 5 minutes, weekly) samples 1,000 random `search_doc` rows on a reader in
chunks of 100 samples (a count, 5.5): it re-tokenises each row's sealed text and checks that a MATCH on
two of its hashes returns the row. A failed sample, or any search statement
failing with `SQLITE_CORRUPT_VTAB` (D15), triggers the rebuild: one transaction
runs `'delete-all'`, deletes `search_doc` rows, inserts `search_pending(retry)`
for every indexable event and marks `searchCoverage`; the `searchIndex` job
rebuilds from the event store with no network while queries report the
`indexing` count in coverage (C95, S11). The full `integrity-check` runs only
inside that rebuild path, before `'delete-all'`, as a diagnostic in the app.

Damage is reported per target. Damage in the message index requests the
rebuild above. Damage in the directory tables (`room_directory_tri`/`_word`,
`people_tri`/`_word`) requests a directories rebuild instead: `'rebuild'` then
`DELETE` on each table (`'delete-all'` is refused on these content tables),
after which the `searchIndex` job recomputes their rows from room state in
chunks. The `searchIndex` job yields while a rebuild request waits.

A query runs on a `query_only` reader and cannot write the request itself; it
reports the damage to the account runtime's sink (`AccountSearchDamage`,
CR-W9-12), which writes `SearchVerificationJob.requestRebuild(of: target)` in a
job transaction of the account's owner (origin `searchVerification`), whose
commit wakes the drain. While another process owns the account nothing can be
written: the damage is logged, and the next query that meets it reports it again.

### 14.9 Server search

For unencrypted rooms whose coverage is `gapsRemain`, the server is searched by
itself when results open and when the person scrolls past the last local hit,
never while typing (search spec C2, O3; until 2026-11-16 a "search older
messages on the server" button did it). The request carries the query in the
server's terms (a phrase stays a phrase; modifiers the filter can express go in
the filter, the rest are applied to the hits locally) and asks `order_by: rank`
under Most Relevant and `recent` under Newest and Oldest. As built it issues `POST /search` (`room_events`, `order_by: recent`, matching the local order,
`event_context` with 3 before and after, filter restricted to those rooms).
Results and their context are merged as islands (7.5, `Arrival.serverSearch`)
and indexed inline, so opening a result needs no further request and the
next local query finds them. Errors are shown inline once per query without
URLs or tokens; pagination stops on error until retried (SEARCH-10).

FabricSearch sits below FabricAPI, so the account runtime implements the
request (`AccountServerSearch`, FabricRuntime, one per lease) and FabricSync
merges each page (`ServerSearchIslands`): every result with its context is
merged at `MergeSite.island(focus:)` (folded where it overlaps stored events or
another result's context), in one `.pagination(trace, .focus)` commit for every
9 results of a page; a result naming a room the request did not filter
on is left out. The filter's `limit` is 20 results
(`ServerSearchRequest.resultLimit`), stored 9 to a
commit (`resultsPerCommit`, the inline budget of 64 documents divided by the 7
events of a result and its context), so every event a page stores is indexed by
the commit that stores it. The
request leaves `keys` at the spec default, so the server searches
`content.body` of messages, `content.name` of `m.room.name` and the topic of
`m.room.topic`, and matches by its own token rules (a stemmed "planning" for
"plans"). The page carries the response's `highlights` (user text, never
logged). Every result of a stored page is listed by event ID on one reader
snapshot (`ServerSearchHitReader`), whether or not the local post-filter can
match it: a message, sticker, poll or decrypted event with the indexer's
effective text (`SearchClassifier`), an `m.room.name` with the new name, an
`m.room.topic` with the `text/plain` rendering of `m.topic`, else `topic`. Each
hit says what kind it is (`SearchHitKind`) and emphasises the server's
highlights (`SearchEmphasis.serverHighlights`); the local hits' rules apply
(redacted events, events the store lacks and notices outside the notices room,
14.2, are not listed). The search view merges the page's hits with the
refreshed local page by event ID (`SearchMerge.merge`): the local hits keep
their order (14.5 "Order"), a hit both found keeps its local place, and the
hits only the server matched follow, newest first (a result without a document
orders by its `origin_server_ts` clamped like a document key), labels each against the hits shown when the page arrived (`.both` or
`.server`), and keeps the server's hits with the query's results, so loading
the next local page or the next server page drops none (CR-W6-14, amending
CR-W6-11). The offer follows the same rooms as the filter: every local page
carries the rooms of its scope a server search would name
(`SearchPage.serverRooms`, from `ServerSearchRooms.eligible`: confirmed
unencrypted, `gapsRemain`), and the view offers the server search only when it
holds one, so a scope of encrypted rooms or rooms of unknown encryption is
never offered a request (`search.md`: the search does not include encrypted
rooms; CR-W6-15). An answer FabricNet classifies as
`rejected(.unrecognized, status:)` (`M_UNRECOGNIZED`, a 404 or 405 without a
Matrix body, a 501) ends the page as `ServerSearchFailure.unrecognized`, a
server that does not search; every other failure is `.failed(FailureClass)`.

---

## 15. Identity and store as one unit (DC side)

EI owns binding, rollback and copy detection (backbone 10.1). DC provides:

| Item | Mechanism |
|------|-----------|
| One directory per (user, device) | `AccountKey` (backbone 3.1); `store_identity` row written at creation and never updated. |
| Store identity for the mirror | `StoreIdentity { storeId, userId, deviceId, commitSeq }` readable without ownership; `CommitSeq` is monotonic across generations (backbone) and is carried for diagnostics only (rollback detection uses EI's custody watermark, EI 1.7). |
| A hook for EI's Keychain mirror | `CommitObserver` registered by EI on the owner's `FencedWriter`: called after `COMMIT` with the `CommitRecord`; EI's `CustodyMirror` starts the Keychain watermark write when the commit advanced `identity_binding.watermark` (EI 1.7). Outbound remote steps await that write (12.2). |
| Reaction to a verdict | `StoreIdentityVerdict.rolledBack` or `.copied` (EI) triggers DC's continuity loss (6.8) after EI has made the crypto store unusable for Olm; DC keeps history read-only usable and never deletes. |

---

## 16. Bounded growth and compaction

| Class | Policy |
|-------|--------|
| Room state, members, receipts (latest per key), account data, summaries, crypto | Permanent, bounded by the account's rooms and members. |
| Events of encrypted rooms | Evictable under the same rule as unencrypted rooms (attack R1-P13), because the keys are not evicted: inbound Megolm sessions are kept permanently (they are small and EI never deletes them), so a re-paginated page re-decrypts locally; the evicted rows are the raw event, the sealed decrypted payload, search and relation rows. Undecryptable events (no session held) are never evicted. A per-account setting "Keep all encrypted history on this Mac" turns eviction off for encrypted rooms and is shown with the encrypted share of storage. |
| Events of unencrypted rooms | Evictable when the store exceeds its budget (default 4 GB, configurable): whole pages older than the newest 5,000 events of rooms not opened for 30 days, oldest-touched first; a page is replaced by a gap whose `backward_token` is the boundary token recorded with the page (`timeline_gap` of cause `eviction`); search rows and relation rows of evicted events are deleted; coverage becomes `gapsRemain`. |
| Notification horizon | Eviction moves the room's `notify_horizon` up to the key of the first kept item in the same transaction (stricter than the newest evicted key, see the table below), so a re-paginated evicted event is never a notification candidate again, and never evicts a range that holds a gap with open `notify_gap_work` (PN 1.7.3). |
| Notification history and suppressed rings (PN 1.7.1, CR-W7-19, CR-W7-21) | Kept by count, not by event: they outlive their events, so eviction never shrinks them. They take a share of the budget: each compaction run's pruning phase trims them, oldest first and at most 500 rows a chunk, to one history record of each kind per 800,000 bytes and one suppressed ring per 2,000,000 bytes of the budget in force (`EvictionParticipant.budgetTrimmed`), never more than PN's `notify.prune` keeps (5,000 and 2,000, the default budget's counts), so their residue scales with the budget like the events'. |
| Quarantine | One `quarantine` row per quarantined room and one `quarantine_item` per key (backbone 3.2; 6.9): bounded by the room's keys; deleted only when the room's repair verifies or the room is forgotten. |
| Interning (`event_ref`) of evicted events (attack R2-PERFORMANCE-07) | Eviction deletes an evicted event's `event_ref` row in the same chunk unless a kept row still references its nid (a receipt or `fully_read` marker, a relation from a kept event, a thread summary, `event_txn` of an own event, a PN candidate not yet pruned, an `event_fetch` row; a PN history record names its event by ID and keeps no integer, CR-W7-19); a later page that brings the event back interns it again. A row kept only because such a row named it is recorded as interning residue (a `job_mark` of `compaction.interning`, the integer as its item), and every compaction run's interning-residue phase, after eviction, releases the recorded rows that nothing names any more (the candidate was pruned, the receipt moved on, the fetch record went) at most a chunk's row bound at a time, dropping the record of an integer whose event is stored again (CR-W13-52). Referenced rows are therefore bounded by the kept rows that reference them now, so interning residue no longer grows with all history ever received. `event_txn` rows of evicted own events are deleted with them. |
| Replay guard (`megolm_index_use`, EI 1.5) of evicted events | EI's table; its residue must be bounded under eviction and it must not pin `event_ref` (EI: keyed by session and index with an event-ID digest, compacted per evicted range). `ReplayGuardEvictionTests/replayGuardResidueStaysBoundedUnderEviction` (one row per retained decrypted event after each round) and the growth test below fail if it is not. |
| Intents | Succeeded intents deleted when recorded (backbone 4.2); failed and parked ones remain until the user acts. |
| `event_fetch` | Negative rows older than 100,000 commits deleted. |
| `space_hierarchy_cache` | Pages of spaces no longer joined (the account left or was banned) deleted; pages of spaces never joined (unjoined intermediates, a previewed or invited space, 9.6) stay, since the cache exists for them. |
| Staging files | Staged media is ciphertext under random names (12.5); no plaintext staged file exists to delete (`decryptForUpload`'s temporary plaintext lives outside `staging/` and ends with its step). A cancelled or dismissed send's files are deleted by the next pass of `StagedMediaSweep` after its intent's deletion committed (12.5); a failed send keeps them until the user dismisses it, for Try Again. A succeeded send's staged ciphertext stays until the app's media repository has imported it into its cache (`OutgoingMediaReader.markImported`, ES 1.5.7) or 10,000 commits have passed, whichever comes first, and the next pass deletes it once its hold ended. Spilled bodies live under `staging/spill/` with one fixed name per concurrent reader (`sync.json`, `bootstrap.json`, `intent-<intent id>.json`), overwritten by a retry, so a crash loop on a large catch-up keeps one file, not one per attempt (attack R2-INTEGRITY-15). They are process scratch that no committed row depends on: every reader refetches when its file is missing (6.3, 6.5, 6.9), so `LeaseAcquirer` empties the directory at every acquisition, and each file is also deleted after the commit that consumed it (the final segment, the chunk's last part, the intent's last `applyState` chunk or its terminal transaction), so an owner that runs for weeks keeps no file of a finished repair (backbone 2.1; attacks R3-INTEGRITY-06, R3-PERFORMANCE-03, R3-PERFORMANCE-07). |
| WAL | `journal_size_limit` 64 MB; commits never checkpoint (`wal_autocheckpoint = 0`); each writer's `BackgroundCheckpointer` runs a `PASSIVE` pass on its own connection between transactions once the log holds 4,000 frames (2.1); the compaction job runs `wal_checkpoint(TRUNCATE)` on a separate connection with `busy_timeout = 0` and records `checkpointDeferred` when any reader in any process holds the WAL, retried at its next run; never on a timer (attack R1-IC-13, backbone 9.1 agent idle rule). |
| Free pages | `PRAGMA incremental_vacuum(2000)` per compaction chunk when the freelist exceeds 10% of pages. |
| FTS segments | `'merge'` chunks when idle (14.4). |
| Forgotten rooms | "Forget" (user action with `DestructiveConsent`, backbone 5.4) deletes the room's events, timeline, search and relation rows in compaction chunks; so does Remove from List of a held room (10.5), which sends no request. |

`compaction` is an `anyOwner` job triggered by commit counts and the store
budget, never by time: the always-on agent compacts too, so growth is
controlled even when the app rarely starts (S7), and an idle agent is never
woken for it. A compaction that ends with the store still over budget (nothing
evictable remains: the user keeps all encrypted history, or permanent classes
alone exceed the budget) records the size it reached as `CompactionRecord.budget` (`BudgetStanding.overBudget(reached:commit:)`), exposed through `StorageReport` and shown in settings with the per-class
breakdown; the budget trigger fires again only after the store has grown 5%
past that size (or after 20,000 commits), so it never re-runs without being
able to make progress (attack R2-PERFORMANCE-07). The bounded-growth test
`storeGrowthPerDayIsZeroOnceEvictionSettles` (owner decision 18, docs/TESTING.md
rule 3; CR-W13-52) replaces round one's simulated year at R1-P13 volume: zero
growth of a periodic day bounds any number of days, so the store's budget
holds for a year whatever the volume once every residue class settles. It
runs at the store level through the production writers (sync batches merged
at the live end with their page boundaries, a new Megolm session each day
delivered and every event decrypted by EI's ingest, the account's read
receipt at the newest event) with the jobs an owner drains after its commits
(`compaction` over its real participants and PN's `notify.prune`, its windows
lowered), in a `JobDrain` on a manual clock without jitter, a run started
every day and the newest page kept. After 2 settling days, each of 2
measured days changes the exact row count of no table but `inbound_megolm`
(the day's session, kept for good) and that session's pending-evidence mark:
events, interning, decrypted payloads, the replay guard, candidates, search,
timeline items and page boundaries settle at what the kept page needs, so one
row kept per day shows as a delta of one. The 4 GB trigger arithmetic (the
limit, free pages, the 5% re-trigger and the commit period) is checked on a
fake `StoreSpace` (`CompactionConstantsTests`), which also pins this
section's production numbers; the rule tests run at lowered policies and page
spacing. Growth is never read as bytes (docs/TESTING.md rule 3). Storage use per class is
shown in settings. Pages are tracked for eviction by recording, for each
back-pagination page, its `end` token on the page's oldest item
(`timeline_page_boundary(sequence_id, order_key, token)`), so an evicted range
can always be paginated again.

How the job does it (W12.3, BB CR-W12-11):

| Part | Rule |
|------|------|
| Page boundaries | A back-pagination page records its `end` on its oldest event in the main sequence (`TimelineMerge`, step 5). A sync timeline's `prev_batch` is the same kind of token for the batch's oldest event, and most history arrives by sync, so a live batch records one too, unless the newest boundary before it is fewer than 100 main items away (one token per page of a busy room, not per event). An island's boundaries are dropped when it folds, because folding re-keys its items. |
| Run | A run starts when `CompactionTrigger` says so (the commit counter, the job's record in `compaction_state`, the store's live pages and the forgotten-room marks; no clock is an input) and goes through its phases one chunk per transaction: forgotten rooms, pruning (then the participants' rows kept by count, trimmed to their share of the budget in force), eviction (while the live bytes exceed the budget), interning residue (the recorded `event_ref` rows that nothing names any more, see "Interning" above; CR-W13-52), vacuum, one maintenance step per participant (FabricSearch's FTS `merge`), then the `TRUNCATE` checkpoint off the writer and the run's record (`last_run_commit`, `checkpoint`, `over_budget_bytes`). Where a run stands lives in the job's memory only: each phase re-reads what is left, so a run cut short by a crash or a handover simply runs again when the trigger next fires, which it does because the unfinished run wrote no record. The budget compares live pages (`page_count - freelist_count`), not the file, so the job never evicts more to pay for pages it already freed. |
| Evictable rooms | Rooms whose newest opening (`room_opened`, written on the homeserver's clock by the `sync.roomOpened` command the UI role submits when the receipt gate reports a room shown, PN 1.11.3) is older than 30 days, and rooms never opened, oldest-touched first (never opened, then by opening, then by `last_stream_commit`); encrypted rooms only while `encrypted_history` is `evictable`. The budget and that setting are the user's (`sync.setStorageSettings`); the host's `evict` line replaces them for one run (PN 4.3). |
| Ranges | A range is a run of events of the main sequence that ends right before an event holding a boundary token, starts after the last gap, boundary or held event before it (or at the boundary event that ended the previous range), and gathers consecutive pages up to 200 events (a page is never split). It never reaches the newest 5,000 events, nor past the user's read position (the receipt and join terms of DC 11.3, a lower bound of the position, so unread counts never change), nor an undecryptable event or an event of a thread (thread order and counts live outside the main sequence). The bound is main's position, and a thread's position may be older (a `thread_id: main` receipt moves only main's), so the eviction's gap can lie after it: the eviction places no event, so `UnreadCounts` counts every row of the room again in the same transaction (11.4) and the thread rows take the gap's flag. A range whose older neighbour is a gap with open `notify_gap_work` is refused (PN), and the walk goes on after it. Eviction always makes progress (CR-W13-68): held items (undecryptable events and the events of a thread) are never evicted, but they never stop the events after them from going. A chunk walks a bounded window of the room's main sequence (`eventsPerChunk` × 4 + 64 items, wider only while one page fills the whole window); a window without an admissible range ends the chunk with `RoomEvictionOutcome.walked(resumeAt:)`, and the run keeps the room's `EvictionCursor` across chunks, so the next chunk reads on past the held items instead of giving the room up; after an eviction the cursor stays at the range's older neighbour, so a rolled-back chunk is walked again. A range may end right before a held event that carries a page-boundary token (the event stays, and its token paginates the range again). The cursor lives in the run's memory, so a new run starts at the oldest end (`EvictionRuleTests/heldEventsBeyondOneWalkNeverStopTheEvictionOfTheEventsAfterThem`, `EvictionRuleTests/aPageLongerThanOneWalkIsStillEvicted`, `EvictionRuleTests/anOpeningBoundaryLeavesWithAPageReachedFromTheWalksCursor`). |
| Eviction | The range's items and page boundaries go; a room-start or visibility boundary that opened the sequence goes too (search coverage then reads `gapsRemain` from the top item); the gap takes its place, or the older gap right before it takes the range's token and the cause `eviction` and keeps its ID (7.3: gaps never sit next to each other). The room's `notify_horizon` moves up to the key of the first kept item: every event a later page brings back is placed below that key, which is stricter than "the newest evicted key" (a re-placed event can sort between the newest evicted key and the first kept item). |
| Pins | An event leaves the timeline but keeps its `event` row and everything derived from it when its row is still read: a state event, the room's latest event, an event the outbox names, a redaction (a kept event's `redacted_by`), a call's event (the call history), and every event joined by a relation, in either direction, to an event that stays, so no kept relation, aggregate or edit names a deleted row. A pinned event is "known but unplaced" and a later page places it again. |
| Deleted rows | For every other evicted event: its `event` row, `event_txn`, relation rows (as the relating event), reaction aggregates, effective content, thread assignment, search rows (with the coverage counters' exact deltas) and, through EI, its decrypted payload and replay-guard row (`eventsEvicted`). Its `event_ref` row goes unless a kept row names the integer (receipts and their thread roots, the fully-read marker, desired own markers and their thread roots, relations, a thread's latest reply, a thread unread scope's root, `event_fetch`, a notification candidate (a notification history record names its event by ID, so it keeps none, PN 1.7.1, CR-W7-19); each asked by a seek of the event, through `receipt_event`, `receipt_thread_root`, `receipt_outbox_event`, `receipt_outbox_thread_root`, `thread_summary_latest` or a key, never by a read of the room's receipts, markers or threads, so a chunk's cost does not grow with the members holding a receipt; Law 11, 17, CR-W12-24; a thread rooted at a deleted event loses its summary and order in the same purge, before the seeks, so they name nothing and are not asked; `evictionKeepsTheEventReferenceThatOneKeptRowNames`, `forgottenRoomKeepsTheEventReferenceThatOneKeptRowNames`) or it holds the greatest integer: `event_nid` has no `AUTOINCREMENT`, and keeping the greatest row means no integer is ever handed out twice. |
| Participants | `EvictionParticipant` (FabricSync) is implemented by PN's ledger (refusal beside open gap work, the horizon move, the integers of candidates, a forgotten room's history records (`forgottenRoomRowsDeleted`) and its deleted events' suppressed rings, and the budget trim of both (`budgetTrimmed`), CR-W7-19, CR-W7-21), FabricSearch (documents, coverage, FTS `merge`, adapted by the runtime because FabricSearch cannot import FabricSync), EI's decryption (undecryptable events held in place, `eventsEvicted`, `eventsForgotten`) and the call history; the runtime composes them (`AccountCompaction`). |
| Forgotten rooms | The forget step of `sync.membership` writes a compaction `job_mark` keyed by the room ID in the transaction that records the server's forget, and `sync.removeHeldRoom` (Remove from List, 10.5) writes it in the transaction that drops the held room; the job deletes the room's non-state events, their derived rows, its timeline items, gaps, boundaries and sequences, and its accepted third-party invitation tokens (9.9, with the timeline structure), and keeps its state. A room joined again before the deletion finished keeps what is left. The events go in passes over the room's rows of `event_room_type` in (type, integer) order: a chunk reads at most 500 rows after the place the previous chunk stopped, state rows included, and deletes the non-state ones among them, so a chunk never steps over the kept state again and its cost does not grow with the room's state (Law 11, 17; `forgottenRoomChunkCostDoesNotGrowWithTheStateItKeeps`). Where a pass stands lives in the run's memory; a pass that deleted something is followed by another from the start, and the timeline goes only after a whole pass found nothing, so a chunk whose progress was lost or an event stored behind the pass is still deleted. Between that pass and the timeline, the participants delete their rows of the room that name no event (PN's history records, kept by event ID, CR-W7-19), at most 500 a chunk shared among them, until none deletes anything, so the room stays waiting until they are gone and no chunk outgrows its bound. A deleted redaction keeps its `event_ref` row when its own target stays and names it in `redacted_by` (one seek per redaction, never a walk of the room's events). |
| Re-paginated pages | Events a fetch places or stores (pages, `/context` islands, fetch by ID) are decrypted in the fetch's transaction with the stored inbound sessions (`FetchedEventSettlement`, EI `decryptFetched`), so an evicted encrypted page decrypts locally when it comes back. |
| Free pages | New account stores run `VACUUM` right after `auto_vacuum = INCREMENTAL` (2.1): the writer connection had already switched the empty file to WAL, which left auto-vacuum off, and `incremental_vacuum` returns nothing without it. A vacuum chunk that frees no page ends the phase. |
| Storage use | `StorageReport` reads SQLite's `dbstat` on a reader snapshot (a walk of the file, asked for by settings only): bytes per class (history, search, rooms, crypto, notifications, interning, work, bookkeeping; every table of this build named), the free pages, the raw bytes of all events and of encrypted rooms' events, and the compaction record (settings, `overBudget(reached:commit:)`). |


### Removals leave the disk

A removal (a deleted message, a removed reaction, a taken-back vote, an edit that replaces a message's text) takes its
content out of the rows; three rules take it out of the files as well, so what remains is not readable from the store
file, its write-ahead log or the media cache (the lead's order of 2026-11-17, after
`.build/reviews/what-a-removal-leaves-on-disk.md` found a removed text of a room without encryption, and the emoji of
every removed reaction, readable in the files after every row was gone):

| Rule | What it does | Proof |
|------|--------------|-------|
| `secure_delete = ON` (2.1) | Every connection that writes zeroes what a delete or update frees: the cell bytes in the page and the pages it frees, overflow pages included. `FAST` zeroes only within pages, so a row over about 4 KiB (a long message) kept its tail on the freelist. | `RemovalLeavesTheDiskTests.aDeletedMessageLeavesNoByteInTheStoreFile` reads the file's bytes after a short and a long message are deleted. |
| The fold (`RemovalFold`, FabricSync) | The transaction that applies a removal adds a `job_mark` of `store.removalFold` (`RedactionCascade.redact`, and the relations index when an edit becomes a valid replacement). The owner's fold, a supervised loop of the lease in either role, runs `wal_checkpoint(TRUNCATE)` on a connection that never waits 2 s after the first waiting removal (a burst costs one fold); a reader holding the log makes the attempt `deferred`, and the fold tries again every 5 s until one passes, then deletes the marks it read before that attempt and truncates once more. Bound: the log holding a removal is emptied 2 s after the removal's commit with no reader on it, within 5 s of the last reader letting go otherwise, and 2 s after the next owner's lease begins when the process ended first (the marks are durable). Before, only a compaction run truncated the log, every 20,000 commits and never on an idle store. | `aDeletionEmptiesTheLogWithinTheGatherTime`, `aReaderHoldingTheLogDefersTheFoldUntilItLetsGo`, `theNextOwnerFoldsWhatTheLastOneLeftMarked`, `aRemovedReactionLeavesNoByteOfItsKey`, `anEditEmptiesTheLogToo`, on the manual clock, reading the log's bytes. |
| Attachments (`RedactedMedia`, FabricSync; ES 1.5.3) | `RedactionCascade.redact` reads the attachment URIs of the event as stored before it rewrites it (the clear content, or the decrypted payload it is about to erase): `url`, `file.url`, `info.thumbnail_url`, `info.thumbnail_file.url`, and the same of `m.new_content`, for a message or a sticker, and marks each (`job_mark` of `media.redactedRemoval`). The `anyOwner` job `RedactedMediaRemovalJob` (FabricRuntime) removes every cache file each URI can have (`MediaCacheFiles`, FabricAPI: every source kind and variant, with partial downloads), without the cache's index, which only the app opens. | `RedactedMediaRemovalTests` reads the cache folder; `MediaResourceKeyTests.theNamesRemovedWithoutTheCacheAreTheCachesOwn` pins the names to the cache's. |

What a removal does not take: an edit leaves the original's own row (an edit adds a version and removes none, as on the
server), and the search file (2.8) and today's blind index keep what their own rules keep, inside sealed pages or as
keyed tokens.

---

## 17. Performance budgets

Each row is a product target and is protected by a counted test in the normal suites (backbone Law 22, owner
decision 18, docs/TESTING.md rule 4): SQLite statement steps, rows per chunk, plan shape, and the same work at two
store sizes where the budget says the cost follows the change. No row's mechanism is a time: chunks, parts and
segments stop at a count (5.5, 6.4, 6.9), so a transaction's size, its crash points and its chunk boundaries are the
same on a slow and a fast machine, and a slow machine takes longer per chunk. The times are measured by `FabricBench`
(release mode, seeded stores) and the `*ReportTests` suites into the release report, which never fails a run
(`scripts/bench.sh --report`, CR-W13-26). Backbone budgets apply unchanged; these are DC's. A row marked *report
only* says why no count bounds it further.

What gates is counted work (docs/TESTING.md rule 4, CR-W13-69): the segment transaction's bookkeeping visits
(`WriteTransaction.bookkeepingVisits`, one tally the transaction owns that every set built from its marks counts into)
and projection steps grow at most linearly with its rooms and with the parts
of an oversized room (`SummarySegmentWorkTests`, `SegmentBookkeepingWorkTests`); a catch-up unit runs exactly the same
steps on stores of 5 and 50 rooms, since `RoomListOrder` seeks the predecessors of the changed rooms by
`room_summary_successor` and `UnreadCounts` the gaps of one sequence by `timeline_gap_sequence` (Law 11, CR-W13-75), and
a catch-up stopped after each unit in turn and requested again each time resumes to the uninterrupted store
(`SyncEngineCatchUpWorkTests`); a new message's unread counts are a delta, the same steps at 110, 1,100 and 11,000
unread (`UnreadApplyWorkTests`); the room list's first page costs the same steps at 100, 1,000 and 10,000 rooms
(`RoomListVolumeTests`); and a job chunk handles at most the policy's rows (`CompactionChunkWorkTests`). Two units of
schema work grow with the store's events, and no other may: the `sync` 4 to 5 step, which fills `accepted_invite_token`
in one pass over `event` (8 SQLite steps per event), and the `sync` 6 to 7 step, which builds `event_member_key` and
nothing else (3 steps per event). Each is one statement over the rows of `event`, run once per store at its upgrade;
building an index is a single SQLite statement that cannot be cut into chunks, so the product owner accepted it, like
the 4 to 5 step before it, as a known one-time unit, kept in a step of its own so no other work rides on it
(CR-W13-75). The 100 ms row below stays a bench report for both.
`FixtureMigrationTests/everyFixtureMigratesInUnitsWhoseStepsDoNotGrowWithTheEvents` names the two, bounds them at 12
and 4 steps per event, and fails for any other unit whose steps differ by more than one between 1,000 and 10,000
events.

| Operation | Target (reported) | Protected by (gating count) | Reported by |
|-----------|-------------------|-----------------------------|-------------|
| Parse a 1 MB sync body | 5 ms (200 MB/s) | *Report only*: one pass of the tape parser over the bytes, a constant cost per byte that no count of Fabric's bounds further; what it holds is a count (parts of at most the layout's byte limit, `StreamReaderTests/partsRespectTheByteLimitAndKeepOversizedElementsAlone`) | `sync.parse` |
| Normalise plus prepare, 50 rooms, 200 events | 20 ms off the writer | The cursor reads at most one part per step (`SegmentCursorReadBoundTests/toDeviceReadsNeverExceedOnePartPerCursorStep`) and every unit stays within the room and event bounds of `SegmentBudget` (`SegmentCursorTests/roomUnitsStayWithinRoomAndEventBounds`) | `sync.normalize`, `sync.prepare` |
| Sync segment transaction, 50 rooms changed | p95 under 200 ms (backbone 9.1), target p50 under 40 ms; also for every segment of a 1,500-room catch-up (BB-A22) | Bookkeeping visits and projection steps linear in the segment's rooms and parts (`SegmentBookkeepingWorkTests`, `SummarySegmentWorkTests`); each unit of a catch-up runs the same SQLite steps on stores of 5 and 50 rooms (`SyncEngineCatchUpWorkTests/catchUpUnitStepsAreEqualOnStoresOfFiveAndFiftyRooms`, Law 11, CR-W13-75) | `sync.commit`, `sync.segment`; `LargeCatchUpReportTests` |
| `UnreadCounts` apply, 40 rooms with 1,000+ unread each, one new event and five foreign receipts per room per batch | under 2 ms per batch (receipts cost nothing, 11.4) | `UnreadApplyWorkTests` (CR-W13-75): the batch's projection steps are equal at 110 and 1,100 unread per room over 40 rooms and at 110, 1,100 and 11,000 in one room, an own receipt's recount costs the same at 1,100 and 11,000 events, and five foreign receipts per room run none | `sync.commit` |
| Single new message: response bytes to change-feed publish | p95 15 ms | The message's unread counts are a delta (`UnreadApplyWorkTests/newMessageCostsTheSameStepsAtAHundredTenElevenHundredAndElevenThousandUnread`), its segment costs its own room's marks (`SummarySegmentWorkTests`), and its index work is the same in a room of 30 and of 600 messages (`SearchIndexTests/oneNewMessageCostsTheSameIndexWorkInLargeAndSmallRooms`) | `sync.request` end to `sync.commit` end |
| Room list first page query, 2,000 rooms | 5 ms | The same statement steps at 100, 1,000 and 10,000 rooms (`RoomListVolumeTests/firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms`) | `store.transaction` (reader) |
| Room list update after a batch touching 500 rooms | 50 ms (R7) | Summary and order work linear in the segment's rooms (`SummarySegmentWorkTests/roomsOfASegmentCostWorkLinearInTheRooms`), the same steps per unit at 5 and 50 stored rooms (`SyncEngineCatchUpWorkTests`), and one reader transaction per list update (`RoomListUpdateTests/viewModelUpdateUsesOneReaderTransaction`) | `sync.commit` |
| Timeline window open from the store, 60 rows | 3 ms query | The window statements are hot and no hot statement's plan scans `timeline_item`, `event` or another large table (`StatementPlanTests/hotStatementsNeverScanLargeTables`); the window holds at most 400 items in pages of 100 (7.8) | `timeline.window` |
| Pagination page apply, 50 events | 20 ms | The timeline writes are hot statements under the same plan check (`StatementPlanTests/hotStatementsNeverScanLargeTables`); a page boundary is recorded at most every 100 main items (`PageBoundaryTests/syncBatchesRecordABoundaryAtMostEveryHundredItems`) | `store.transaction` |
| Merge property tests, seed corpora reaching every merge feature of the 3,000-scenario sweep (CR-W13-58) | under 1 s each | Not a product budget: the unit-test time target of docs/TESTING.md rule 6, measured only by `scripts/test.sh cost`; the sweep itself is the opt-in `MergeSweepTool`, never a gate | `scripts/test.sh cost` |
| Member list first page, 10,000-member room | 10 ms query, 200 ms to first screen after fetch (M13) | The member list's statements are hot statements under the plan check (`StatementPlanTests/hotStatementsNeverScanLargeTables`, no scan of `room_member` or `room_state`); a fetched list is written in bounded parts and is complete only with the last (`LoadMembersTests/membersAreWrittenInBoundedPartsAndCompleteOnlyWithTheLast`) | |
| Message search first page, 1,000,000 indexed events | 100 ms (SEARCH-07), account-wide and scoped to one quiet 300-message room for a term in 60% of the account's messages, warm and after a cold launch | `FirstPageWorkTests/firstPageStepsAreEqualAtTenAndHundredThousandDocuments`: the candidate statement keeps FTS5's rowid order with no temporary B-tree, and each first page runs one candidate batch, examines exactly its 30 hits and runs the same statement steps over 10,000 and 100,000 documents and on fresh readers (CR-W13-51) | `search.query`; `SearchFirstPageReportTests` |
| Room switcher keystroke, 5,000 rooms | 16 ms p99 | *Report only* until a count test lands (CR-W13-123): the directory reads are hot statements, but the word and trigram tables are not among the large tables the plan check refuses to scan, so no gating test bounds a keystroke's rows yet | `search.query` |
| Inline indexing per batch | at most 10 ms | A transaction indexes at most 64 documents inline and leaves the rest to `searchIndex` (`SearchIndexTests/batchOverTheInlineCapIsFinishedByTheJob`), and one new message costs the same index work in a large and a small room (`SearchIndexTests/oneNewMessageCostsTheSameIndexWorkInLargeAndSmallRooms`) | `search.index` |
| Job chunk transaction | under 50 ms (backbone) | Each job's chunk is a count (5.5): a compaction chunk handles at most its policy's rows (`CompactionChunkWorkTests/everyCompactionChunkHandlesAtMostThePolicysRows`), and 5.5 lists the other jobs' counts with the tests that pin them | `job.chunk` |
| Repair chunk transaction, any room size | 50 ms | 2,000 state keys or 2,000 rebuilt keys per chunk (`ProductionBoundsTests/repairChunksAreTwoThousandKeys`, CR-W13-37); chunks end at the same keys in every run (`RepairChunkBoundaryTests`); a snapshot chunk's projection work is equal in a room ten times larger (`SnapshotChunkWorkTests/snapshotChunkProjectionWorkIsEqualInARoomTenTimesLarger`) | `store.transaction` |
| State part of an oversized room (500 state events or 512 KiB of event bytes, 6.4), in a sync response, the skeleton or a bootstrap chunk, including its `applyMembershipChanges` | 50 ms; peak memory of the part under 8 MB (agent) | The part bounds are pinned (`ProductionBoundsTests/segmentBoundsAreBackboneTwoPointOnesValues`) and a large room is cut at them (`SegmentCursorTests/standardSegmentLimitsSplitLargeRoomIntoPartsOfAtMost500Events`); bookkeeping and projection work grow linearly with the parts (`SegmentBookkeepingWorkTests/partsOfOneRoomCostBookkeepingLinearInTheParts`, `SummarySegmentWorkTests/partsOfOneRoomCostWorkLinearInTheParts`); each part tracks only its own members (`SyncEngineLargeRoomTests/encryptedJoinLargerThanAStatePartTracksMembersPartByPart`) | `sync.segment` |
| Sender lookup: unknown sender placed to its name rendered | p95 1 s on a reachable server | *Report only*: one profile or state request to the server, whose round trip no count of Fabric's shortens | `sync.commit` |
| Schema step on a 100,000-event store | 100 ms (backbone) | `FixtureMigrationTests/everyFixtureMigratesInUnitsWhoseStepsDoNotGrowWithTheEvents` (above: the two named units at most 12 and 4 steps per event, every other unit within one step between 1,000 and 10,000 events) | `store.migrationStep` |
| Store size excluding search, per event | at most 3x the raw event bytes (C76) | *Report only*: a storage figure, not work; growth over time is the count of 16 (`StoreGrowthTests/storeGrowthPerDayIsZeroOnceEvictionSettles`) | storage report |
| Agent SQLite memory | cache 4 MB writer + 2 MB reader, no mmap | *Report only* until a count test lands (CR-W13-123): the values are the connection pragmas of 2.1, which no test pins yet; the agent's footprint is a report | `AgentSoakReportTests` |

---
## 18. Failure-mode defenses

Test names are Swift Testing functions; counterparts in brackets (T tuwunel,
N matrix-nio, V vodozemac, P fault proxy, D disk image). "Backbone" means the
mechanism is backbone-wide and DC's part is named.

### 18.1 Critical modes in scope

| Mode | Failure | Fabric mechanism (impossible by construction because ...) | Why Element's fix did not hold, and why this holds | Regression test |
|------|---------|----------------------------------------------------------|----------------------------------------------------|-----------------|
| C16 | Sync loop dies or stalls silently | `SyncEngine` is a `SupervisedLoop` whose only exits are typed (backbone 6.4); every response class maps to a retry or a `blocked` state with a visible reason (6.3), there is no terminal state while the session is valid, continuity loss is a normal transition (6.8); the non-advancing guard bounds spins; liveness includes received bytes, so the watchdog restarts only a silent request; transaction bodies are synchronous, so no handler or UI callback can run under the writer. | Element fixed each stall locally, and handlers re-entered the SDK under the sync lock (rust-sdk#5091); M_UNKNOWN_POS ended the service (element-x-android#7692). Fabric has no "terminated" case to reach and nothing external executes inside a transaction. | `loopOutlastsAWakeAnHtml500AndASilentServerAndPlacesEachNextMessage` (scripted failures, manual clock), `fullDiskAtEveryOrdinalNeverShowsAnEncryptedRoomUnencrypted` (TestVFS, CR-W13-74), BB-A21, BB-A24 |
| C17 | Lazy-loaded members stale after gaps | `member_coverage` is an enum (6.7); incremental requests never lazy-load members, so state deltas carry every membership change across limited timelines and coverage stays complete; any lazily answered response, epoch change or continuity loss sets it to `partial`; `RoomFactsSource.members` returns completeness, and the encrypt step cannot run on `partial` (9.3, 12.4); tuwunel's full membership in encrypted rooms (D6) is not relied on (`lazy-everywhere` profile, `memberCountMismatch` repair). | Element assumed its cached list stayed valid; Synapse hid the bug by disabling lazy loading on gappy syncs, Conduit-family servers exposed it. Fabric asks for complete deltas and still receives completeness as data, so the server's behaviour does not enter the decision. | `carolJoinedDuringGapDecryptsFirstMessageAfterReconnect` [T N×2 P], `rejoinDuringGapDecryptsForTheInteropPeer` [N, on a `HostRig`, nio the oracle], `memberWhoJoinedInAGapGetsTheKeyWhetherOrNotTheServerLazyLoadsMembers` [N, on a `HostRig`, nio the oracle, `asIs` and `lazyEverywhere`], `unencryptedLazySkeletonRoomNamesSendersOnDemand` [T N P: Carol joined before the lazy skeleton, which named only the latest sender, then speaks; she is unnamed until one `sync.resolveSenders` fetches the member list, with exactly one members request at the proxy, and then her display name is stored; planned variants, not built: a 600-member room under `lazy-everywhere`, a 6,000-member room with per-sender lookups (`format=event`) and a proxy that strips the envelope to content only, which writes `member_profile_seen`] (attack R3-PERFORMANCE-11) |
| C18 | Position persisted apart from data | Backbone 2.2, 2.6; DC: only the final segment of a response writes `sync_position`, after every idempotent earlier segment committed; bootstrap chunks, pagination, repair and jobs never touch it (6.5, 7.4). | Element ordered writes per store layout and every new store split them again. One database and one write path; new job kinds cannot reach the position because only `BatchApplier`'s final segment holds its statement. | BB-A4, BB-A22, `killAtEveryPipelinePointKeepsTokenAndDataTogether` [T N V] |
| C19 | Two consumers acknowledge one device stream | Backbone 3; DC: only requests carrying `since` acknowledge (D1); bootstrap chunks carry none; sliding sync is not used (6.1); filters are inline. | A merely contacted sliding-sync proxy consumed to-device (element-web#27426); token reuse across protocols (rust-sdk#3993). Fabric has one token type, one endpoint and one acknowledging code path. | BB-A6, `bootstrapChunksNeverConsumeToDevice` [T N V] |
| C20 | Non-atomic or main-thread application | One transaction per response with per-room savepoints (backbone 2.7); publication after commit; repositories return immutable pages; an unknown encryption state blocks plaintext. | Element's accumulator ran on the UI thread; Hydrogen's aborted transaction bricked sync. Here a failing room is quarantined and repaired while the rest commits, and a quarantined DM cannot leak plaintext because `unknown` blocks sends. | BB-A8, `faultInOneRoomQuarantinesItAndBlocksPlaintextUntilRepair` [T N], BB-A14, `quarantinedBatchBecomesGapFilledInServerOrder` [T N P], `quarantineGapFillBeforeNextBatchPlacesEveryEvent` [T N P: limited and non-limited quarantined batches, the fill runs before any later batch for the room; every event is placed once and the mention notifies once] (attack R3-INTEGRITY-01), `readElsewhereInsideQuarantinedDeltaNotNotified` [T N P: the quarantined delta carries the second device's `m.read`; the fill places the events and none is presented, counts are zero] (attack R3-INTEGRITY-03), `coalescingWhileGapFillQueuedOrInFlightKeepsOneFill` [T N P: a later batch coalesces with the quarantine gap while its fill is queued, and again while a page is in flight; the gap keeps its ID, one fill completes it, no work row is stranded] (attack R3-INTEGRITY-04) |
| C21 | Gap detection trusts `limited` | `ContinuityEvidence` (7.3): append only with stream continuity, `limited` false and fewer events than the limit, or overlap; own events are not in `main` before the server delivers them (12.6). | rust-sdk's "all duplicates" heuristic broke once own events were cached (#6190). Fabric never treats its own sends as timeline evidence, and a full batch is a suspected skip. | `limitedRewrittenFalseStillRecordsGapAndRecovers30` [T N P], `ownEventAfterGapDoesNotCloseGap` |
| C22 | Account data clobbered | Shared-document editor (13): GET latest immediately before PUT, typed patch, verbatim unknown entries, park when the touched entry is undecodable, read-back with bounded re-merge, and no resend of frozen bytes after any failure, restart or handover (`resumption = .rebaseFrom(.fetchLatest)`, backbone 4.3). | A guard per call site (rust-sdk#3634) left other documents exposed. Every whole-value write in Fabric goes through one intent kind; there is no other code path that PUTs account data, and that path cannot replay a stale merge. | `directPutPreservesMalformedEntryOrWaits` [T N P], `directEditErasedByAStaleWholeValueWriteIsMergedBackAfterItsReadBack` [unit, `SharedDocumentRaceTests`, scripted server], BB-A27 (`documentRetryMergesTheForeignEditExactlyOnce`) |
| C23 | No self-healing | Anomaly detectors and the per-room repair intent (6.9); every projection rebuilds from primary data with the same per-key formulas (4.1); the production audit compares digests off the writer in the app (4.1). | Element repaired per symptom and kept no general recomputation; "clear cache" was the tool. Fabric's repair is a scoped snapshot replace plus projection rebuild that needs no new code per symptom. | BB-A14, `corruptedNameEncryptionCountRepairedWithinOneCycle` [T], `backPaginationOfTheSeededStateHistoryToItsStartLeavesTheLiveStateAndMatchesTuwunelsOrder` [T N] |
| C24 | Migrations slow, blocking, half-applied | Versioned module steps in fenced transactions, each bounded by SQLite statement steps that do not grow with the store's events but for the two one-time units 17 names (100 ms per step is a reported target, never the gate), data transforms as resumable jobs after the first frame, newer schema read-only (2.6, 2.7, 17). | Heuristic migrations at launch on the main path. Fabric's steps cannot run before the lease, and a step whose work grows with the store fails `FixtureMigrationTests` by its counted statement steps at 1,000 and 10,000 events. | `everyFixtureMigratesAndReadsBack` (`unit`), `everyFixtureMigratesInUnitsWhoseStepsDoNotGrowWithTheEvents` (counted steps at 1,000 and 10,000 events, `unit`; CR-W13-69), `killMidMigrationResumes`, `newerSchemaOpensReadOnlyWithUnchangedHash` |
| C25 | Token advances without data | Backbone 2.2; DC commit order (6.4); idempotent upserts by event ID. | Ordering patches per platform. One transaction holds all effects. | BB-A4 with `stateHashEqualsServerState` [T N V] |
| C26 | Write failures silent or misread | Backbone 5.2; DC: absence only from rows (encryption unknown is a missing row, never "unencrypted"); no read after a failed write is interpreted. | Reads after failed writes returned "absent", read as legitimate. Fabric's encryption decision has no default case. | BB-A10, `fullDiskAtEveryOrdinalNeverShowsAnEncryptedRoomUnencrypted` (TestVFS full at every write, CR-W13-74) |
| C27 | Processes share a store | Backbone 3. | Backbone 9.2. | BB-A1, BB-A2, BB-A3, BB-A7 |
| C28 | Monolithic cache blobs | Normalised schema, writes proportional to the delta, 1 MB row cap (3.3), first frame reads 60 summary rows. | The js-sdk accumulator blob grew with the account. Nothing in Fabric serialises an aggregate. | `RoomListVolumeTests/twoThousandRoomsServeTheFirstPageAndWriteInProportionToChange` (counts) |
| C29 | Store keys unreadable | EI owns custody; DC: sealing failures are `sealingKeyUnavailable` (wait) or `corruptRow` (placeholder), never absence (2.3, 2.4). | Element read a locked keyring as missing. Fabric's codec has no "not found" outcome. | `sealingKeyUnavailableRendersPlaceholdersAndWritesNothing` |
| C30 | Recovery wipes data | `DestructiveConsent` (backbone 5.4); repair and continuity loss delete no events, receipts, outgoing rows or crypto state (6.8, 6.9). | Wipe was the default because no component repair existed. Fabric's repairs are local and non-destructive. | BB-A10, `everyDegradedStateLeavesStoreBytesUntouched` |
| C31 | Encryption prerequisites wedge sending | The echo comes from the inbox (12.8); prerequisites are steps of the room's intent (12.4); key shares are per-device intents (EI) so one slow server affects only its devices; rooms do not share lanes. | Legacy crypto waited synchronously on every device; fixed only by replacing the stack. Fabric's send never awaits a request inside the user path. | `blackholedClaimForOneRecipientDoesNotDelayOthers` [T N P], `tenSendsInFirstTwoSecondsAfterLoginAllDeliver` [T N] |
| C32 | Outgoing messages not durable | Inbox commit before any feedback; import into intents and `outgoing` rows (backbone 4.2; 12). | Element X kept echoes in the timeline and redesigned a year later. Fabric has no in-memory send state. | BB-A11, `offlineThreeSendsSurviveNavigationAndKill` [T N P: the queued rows and each sent row are read at the owner's commits] |
| C33 | Media sends lost or misrouted | Upload steps in the room lane, target room in the command, staged files, resumable transfers (12.5). | Uploads were owned by views. Fabric's uploads are steps of a persisted intent. | `throttledUploadKilledHalfwayLandsOnceBeforeFollowingText` [T N P: the proxy swallows the first upload unforwarded and the kill follows the proxy counting it swallowed; the restarted owner runs without sync, so a stuck lane fails at once] |
| C34 | Pending encrypted events coupled to crypto | Plaintext payload; encryption by the owner at transmit; ciphertext and txn ID committed before the request; echo from plaintext (12.4). | Element encrypted before durable send, in several processes. | BB-A12, `offlineEncryptedSendSurvives503AndKillWithIdenticalCiphertext` [T N V P: exactly one `PUT`, answered 503, before the kill, with the first engine's retry timer at the send's first backoff; the next owner resends at once with the clocks unmoved, so exactly two `PUT`s of the one transaction] |
| C35 | Sending into an unsynced room | Prerequisites read the store (own join observed, encryption known, members complete); DM creation and first send are dependent intents (9.5, 12.4). | Wait-until-synced was added per flow. Fabric's prerequisites are part of the one send kind. | `firstMessageOfANewDirectChatDecryptsForTheInvitedInteropPeer` [N, on a `HostRig`, nio the oracle] |
| C44 | Gaps lost between layers | Gap rows in the store, gap items in every window, `LiveEdgeState`; no window presents events across a gap as contiguous (7.8). | rust-sdk's timeline flattened the event cache's gaps (#4632). Fabric's presentation receives gaps as typed items from the one window query. | `coldRestartShowsCachedRunsGapAndFillsExactly` [T N P], `heldSyncPermalinkIslandIsSplicedIntoMain` [T N P: hold the sync response, open a permalink to a fresh message with more than 10 unknown predecessors, release; one candidate per event, no gapless hole, `syncBatchEventsAlwaysLandInMain` (property)] |
| C45 | Overlaps spliced in the wrong place | One slot per event (unique index, D18); one merge algorithm that never moves stored events and places unknown runs next to known neighbours (7.3); property test against a model. | rust-sdk kept duplicates in old positions and inserted new events at a wrongly placed gap; uniqueness came in 2026. Fabric enforces uniqueness in the schema from the start and records no gap for empty batches. | `overlappingPaginationProducesAtoF` [P], `mergeMatchesReferenceModel` (property) |
| C46 | Spec-optional fields required | OpenAPI-derived optionality; `spec-minimum` profile (6.10). | Developed against Synapse only. The suite runs against tuwunel and a stripped profile. | `.serverQuirks` cases under `ServerFace.specMinimum` (ES 1.13.3), plus unit-level decoding of spec-minimum-pruned responses per operation [T P] |
| C47 | Poison item | `Decoded<T>`, container room IDs, invalid state as absent, per-room savepoints (6.4, 6.6). | Strict decoding patched per field for three years. Decoding is total by type. | BB-A13, `poisonItemsKeepSyncAndPreserveMalformedDirectKey` [T P] |
| C48 | Auth edge cases (data side) | The engine waits in `blocked(.credentials)`; intents park `signedOut`; no data is touched (EI decides recovery). | Element mapped transient failures to logout. DC has no logout path. | `tokenExpiryDuringSyncResumesWithoutLossOrDuplicate` [T P] |
| C49 | Server state resets | Encryption monotonic (9.4); deltas never delete (6.6); complete snapshots replace; own-membership contradictions verified with the state endpoint before acting (9.1). | Element Android remembered encryption ad hoc; the proxy refused "already seen" state. Fabric always applies the latest authoritative snapshot and keeps only security state monotonic. | `olderStateAfterKeepsEncryptingWarnsAndLaterCorrects` [T P], `ownLeaveWithoutEventVerifiedBeforeRemoval` [T P] |
| C50 | Read-after-write | Observation verification, prerequisites, pending shared-document overlay (12.1, 13.2). | Element assumed the server echoed effects. Fabric's dependent work waits on the store. | BB-A19, `messagesSentWhileSyncIsHeldWaitForTheJoinAndDecryptForTheInteropPeer` [N, on a `HostRig`, nio the oracle], `topicEditShowsPendingValue` |
| C81 | Startup hangs (data side) | Typed `StoreOpenOutcome`, no memory fallback, first frame from readers without network or lease, bounded schema steps (2.7). | Linear startup scripts without per-step outcomes. Every DC step has a typed result PN's state machine renders. | `startupFaultMatrixReachesUiOrErrorWithin5s` [T P] |
| C82 | Initial sync huge and non-resumable | Skeleton plus committed chunks; computed requests get a first-byte deadline that covers server compute (120 s doubling to 15 min), idle deadlines after the first byte, liveness from received bytes, streaming parse and bounded segments (6.3, 6.5, backbone 2.2). | Whole-account responses with total timeouts; Element also cut slow responses with watchdogs. Here neither a deadline nor the watchdog can cut a response that is computing or arriving at 20 KB/s or faster (the total bound of `ResponseBounds` leaves the largest accepted answer that much time). | `bootstrapKilledAt20PointsResumesAndEqualsReference` [T], `virtualThrottleInitialSyncCompletesWithNoAbortedRequest` [T P], BB-A24, BB-A22 (40,000-member join and 5,000-member bootstrap rooms in state parts), `blackHoledLongPollIsRepeatedFromItsPositionWithTheNextAttemptsDeadline` [T P: a join whose response tuwunel takes 70 s to build completes on the repeated long poll, which keeps the long-poll class] |
| C83 | Cold launch O(account) | One indexed query of precomputed rows; previews sealed and precomputed; no decryption or request before the first frame (2.7, 10.6). | Clients replayed state and decrypted previews at launch. | `LaunchPathTests/firstFrameMakesZeroRequestsAndZeroDecryptCalls`, `DecryptionCountTests/relaunchOverDecryptedEventsMakesZeroMegolmDecryptions` and `RoomListVolumeTests/firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms` (counts; the 350 ms is ES-B1's report) |
| C84 | Long migrations at launch | 2.6. | 2.6. | `dataMigrationHaltedInAndAfterEveryChunkEqualsUninterrupted` |
| C85 | Room state diverges | Snapshot-only replacement, coverage enums, repair, derived values as projections (6.6, 6.7, 6.9). | js-sdk replayed timeline state; state_after fixes still had holes. Fabric never derives state from timeline replay when `state_after` exists and treats completeness as data. | `kickInviteAndRejoinKeepTheMemberListExactAndDecryptForTheInteropPeer` [N, on a `HostRig`, nio the oracle], `strippedMemberInLimitedSyncForcesMembersFetch` [T N P], `repairNeverMergesTimelineAtLiveEnd` (property: repair with sync commits interleaved between its steps and an island present leaves the main order equal to the reference model; attack R3-INTEGRITY-02) |
| C86 | Missing state sends plaintext | `RoomEncryption` enum, monotonic, `unknown` blocks and fetches, DM creation sets encryption (9.4, 9.5). | Encryption was a boolean derived from whatever state was present. | `messagesSentWhileSyncIsHeldWaitForTheJoinAndDecryptForTheInteropPeer` [N, on a `HostRig`, nio the oracle], `sendWithin50msOfEnableIsEncrypted`, `killBetweenCreateAndRestLeavesUnknown` |
| C87 | List misses triggers | Summary and list order are projections with `decryption`, `redactions`, `receipts` inputs, recomputed in the triggering transaction (4.2, 10). | Listeners per event type, forgotten in refactors. Projections declare inputs, not event types. | `lateKeyReordersAndHighlightsWithoutAnotherMessage` [T N V] plus rename, redaction, invite variants |
| C88 | One bad room breaks the list | Room savepoints, degraded summary rows, open enums, a byte-comparison sort key (10.1, 10.5). | Exceptions propagated by design. Fabric's list query cannot throw on room data. | `customJoinRuleInvalidMxidMissingContentNoCreateKeepList` [T P] |
| C89 | Thread messages dropped | Thread assignment projection, per-thread persisted order with gaps, placeholder roots, single writer (8.5). | Threads model refactor deferred; timestamp checks dropped events. | `lateJoinerSeesReplyUnderPlaceholderRoot` [T N], `fortyInterleavedRepliesOnceInOrder` [T N], `withheldRootDoesNotBlankMainTimeline` [T N V], `threadGapIsFilledWithEveryReplyNioSentInOrder` [T N: a thread gap from a limited sync's `next_batch` filled through `/relations` in several pages], `threadViewAsksForItsThreadGapNotARoomGap` |
| C90 | Redactions not propagated | One transaction cascade; previews and quotes computed at render time from the store; search rows deleted; encryption monotonic (8.7). | Each copy of content needed its own fix. Fabric keeps no copies outside projections. | `redactedOriginalHidesEditEverywhereAndKeepsEncryption` [T N] |
| C95 | Fragile separate search index | FTS5 in the account database, maintained in the same transactions, sealed text and blind tokens under the store's key, integrity check and local rebuild (14). | Seshat was a second database with its own key, process and lifecycle. | `searchIndexingHaltedAtEveryChunkMatchesTheOracle` (every back-fill chunk killed before and after its commit, in process), `flippedStructureByteIsDetectedAndRebuiltToIdenticalResults` |
| C96 | Incomplete coverage, silent | Index on plaintext availability including late keys, per-event outcomes counted, coverage per room returned with results, resumable back-fill (14.4, 14.7). | The crawler stopped or looped on one event and UTDs were never revisited. | `thousandMessagesWithMalformedAndUtdsCoverageThenKeys` [T N V] |

### 18.2 Laws

| Law | DC mechanism | Test |
|-----|--------------|------|
| 1 Acknowledge only what is durably processed | Backbone 2.6; only `BatchApplier` writes the position; bootstrap and pagination cannot acknowledge (D1). | BB-A4, BB-A5 |
| 2 One fenced writer | Backbone 3; every DC write is a `FencedWriter` transaction. | BB-A1 to BB-A3 |
| 3 Durable, idempotent, resumable work | Every DC side effect is an intent kind (12.1); jobs resumable (5.5). | BB-A11, BB-A15, BB-A19 |
| 4 Derived state is a projection | Six DC projections with one formula for apply and rebuild; production audit (4). | BB-A9 |
| 5 One order with explicit gaps | Sequences, gaps, boundaries, merge (7). | `mergeMatchesReferenceModel` |
| 6 Snapshots and per-room repair | 6.6, 6.9. | BB-A14 |
| 7 Decide on whole batches | Commit order 6.4; ledger after all rooms. | `readElsewhereDuringSleepNotNotified` (with PN) |
| 8 Explicit uncertainty, no destruction | Coverage enums, `RoomEncryption`, `UnreadCount`, `SearchCoverage`, `StreamFreshness`; non-destructive repair. | BB-A10 |
| 9 Lenient, lossless, isolated parsing | 6.4, raw bytes stored, unknown keys kept in patches (13.3). | BB-A13 |
| 10 Identity, store, credentials together | 15. | EI's tests plus `rolledBackStoreResetsStreamWithoutDeletion` |
| 11 Cost scales with change and visibility | O(dirty) projections, windows, one-query pages, chunked jobs, capped counting (11.4). | the counted tests of 17's rows; `FabricBench` reports their times (CR-W13-26) |
| 12 Main thread only draws | Repositories are async on reader actors; no DC type is main-actor. | backbone 6.2's main-actor read counts (a test fails when a model's snapshot read starts on the main thread: `CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame`, `TimelineWorkTests`, CR-W13-141); the structural fences that hold today: repositories are `async` on reader actors and no DC type is main-actor, so a main-actor caller can only `await` them, and only FabricSQLite imports SQLite3 (backbone G5, lint L1) |
| 13 One request coordinator | Every DC request goes through `RequestSender`/`TransferSender` (ES); pagination and fetch-by-ID single flight. | `coldStartLoadsShareOneRequestPerIdAndARelaunchedLoaderAsksNothing` |
| 14 Monotonic timers, server freshness | No wall-clock values in DC tables; deadlines on `ContinuousClock`; `origin_server_ts` is display-only except edit selection (D20) and space-child order (9.6), both spec-mandated, the clamped tie-break between rooms changed in the same commit (10.4, 6.5), where the server gives no order, and the clamped search document key (14.3), which orders results the user reads by message time and never orders the timeline. | `skewedClockAndYear2100TimestampDoNotReorder` |
| 15 Supervise loops, surface failures | `SyncEngine` and jobs are supervised; intents end typed; room health, sync health, coverage visible. | BB-A21 |
| 16 Shared documents against the latest copy | 13. | `documentRetryMergesTheForeignEditExactlyOnce`, `directEditErasedByAStaleWholeValueWriteIsMergedBackAfterItsReadBack` |
| 17 Local counts and decisions | 11.3; server hints only as floors for unencrypted rooms. | `rewrittenServerCountsIgnored` [T P] |
| 18 One code path per concern | One merge, one display name, one latest event, one unread classification, one search model, one send kind for all content. | `oneImplementationPerConcern` (20.5) |
| 19 Serialise per room, cancel stale work | Single writer, room lanes, `room_epoch` and gap checks on pagination, repair, member fetch and jobs. | `heldPageIsDiscardedWhenItsGapClosedAndAppliedOtherwise` |
| 20 Every resource has an owner | All DC loops and jobs are children of `AccountRuntime`; staged files deleted with their intents or after import into the media cache; spill files under one fixed name per concurrent reader, scratch that readers refetch when missing, emptied at acquisition and after their consuming commit (16). | agent footprint test, `spilledCatchUpKeepsOneSpillFileAcrossCrashesUntilItsFinalUnitOrTheNextAcquisition`, `repairInterruptedAfterAnyStateChunkResumesFromAFreshSnapshot` |
| 21 Coalesce ephemeral and bulk data | Receipts coalesced per key, typing and presence in memory, coalescing change feed, chunked jobs. | BB-A8 |
| 22 Budgets protected by counts | 17's rows by counted tests; `FabricBench` reports their times. | counted tests; release report |
| 23 Observability without secrets | Categories `sync`, `timeline`, `store`, `migration`, `intents`, `search`; IDs hash-masked; user text unloggable (backbone 7). | BB-A17 |
| 24 Safe strings and locales | Byte identity in SQL (`BINARY`), locale-independent folding (D17). | BB-A18 |

### 18.3 Major modes of DC's domains

| Domain, mode | Mechanism | Test |
|--------------|-----------|------|
| Sync: sliding sync position semantics | Not used (6.1); continuity loss is a normal transition (6.8). | `threeRejectedPositionsBackOffTwoThenFourSecondsThenRestartTheStreamKeepingData` [T P] |
| Sync: state from timeline replay | 6.6. | `oldMemberEventInTimelineDoesNotRevertName` [P] |
| Sync: limited sync clears timeline | 7.3 never deletes; one gap. | `limitedSyncKeepsAnchorEchoesAndAddsOneGap` [T N P] |
| Sync: summaries drift | 10.1. | `previewFollowsEditRedactAndOfflineSend` [T N P] |
| Sync: retry storms | 6.3 guard, item isolation. | `immediateEmptyResponsesAreRateLimited` [P], `invalidMxidInDeviceListsIgnored` [P] |
| Sync: body order | 6.4, backbone 2.1 (two-pass reader). | `roomsBeforeHeadBodyAppliesHeadFirst` [P: rooms precede `to_device` and `account_data`; a push rule muting a room and the keys of the batch's encrypted events apply first], `streamReaderReadsAtMostOneChunkPerRoom` |
| Sync: inline re-decryption | backbone 2.3. | `fourHundredForwardedKeysDecryptAtMostTwoHundredInline` [T N V] (with EI) |
| Sync: membership lifecycle leftovers | 9.1 epochs, section precedence. | `kickAndReinviteWhileOfflineShowsInvite` [T N], `declineReinviteAcceptPaginates` [T N] |
| Sync: initial or catch-up never completes | Computed-request first-byte deadlines, idle deadlines, byte liveness, chunks, bounded segments. | `throttled5MBInitialSyncCompletes` [T P], `three504ThenSuccessCommitsOnce` [T P], `slowFirstByteSkeletonCompletes` [T P: first byte after 90 s], BB-A22, BB-A24 |
| Sync: black-holed long poll mistaken for server work | 6.3 step 3: the repeat after a first-byte timeout is a long poll with an escalated deadline, never a computed request. | `blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds` [T P: the proxy black-holes the long poll past its deadline, a `primaryInterfaceChanged` epoch 10 s into the repeat cancels it and the next long poll is issued within 2 s on the new connection; the waiting counts toward `syncStalled`] (attack R3-PERFORMANCE-01) |
| Sync: yield during a response | 6.3 step 5, backbone 3.3. | `yieldWhileTheResponseFlowsFinishesItsLastUnitWithoutAnotherRequest` [T P: the stop is requested once the engine reports the first bytes of a catch-up the proxy throttles on its virtual clock; every unit commits, the newest message is placed, and the engine's recorded requests (`SyncRecordingSender`) hold that `since` once], `yieldBeforeFirstByteCancelsAtOnce` [T P] (attack R3-PERFORMANCE-04), BB-A33 |
| Sync: oversized encrypted join | 6.4 step 5a, backbone 2.1. | `encryptedJoinLargerThanAStatePartTracksMembersPartByPart` [T N: the engine under a lowered `SegmentBudget` (state parts of 5 events) applies a 29-event encrypted join in state parts, each tracking only its own members (5, 5, 5, 5, 3), every joined member tracked once and the member list complete; `ProductionBoundsTests` pins the production bounds] (attack R3-PERFORMANCE-06) |
| Sending: locked keychain | 12.2, 12.4, backbone 4.4. | `encryptedSendTypedWhileKeychainLockedStaysEditable` [T N: the custody mirror held unavailable; the send shows `waiting(.custodyMirrorWritable)`, an edit rewrites it in place and a cancel deletes it with no redaction; after unlock the remaining send goes out once and nothing was parked; the waits read the row's phase at the owner's commits] (attack R3-INTEGRITY-11) |
| Storage: unbounded growth | 16. | `storeGrowthPerDayIsZeroOnceEvictionSettles` (store-level encrypted days with eviction on: after settling, a day's exact row delta is zero in every table but the day's inbound session, residue included), `fourGigabyteLimitStartsARunPastItAndAgainOnlyFivePercentPastWhereARunStopped`, `overLimitCompactionDoesNotRetrigger`, `evictedEventsReleaseTheirIntegersOnceNoKeptRowNamesThem` |
| Storage: torn crash-safe files | backbone 2.4, 5.2. | BB-A29, `everyPowerCutLeavesACrashSafeFileOpeningWithAPrefixOfItsCommits` and `everyPowerCutKeepsEveryReturnedCommitOfAPowerSafeFile` (a power cut at every durable instant of each kind, CR-W13-44), `durabilityPragmasMatchFileKind` (`checkpoint_fullfsync=1` on every file), `eachFileKindsCommitIssuesTheSyncsItsDurabilityPromises` (test VFS ledger: one full WAL sync per power-safe commit, none per crash-safe commit), `checkpointSyncsTheMainFileOnceWithAFullSync` |
| Storage: orphaned spill files | backbone 2.1; 16. | `spilledCatchUpKeepsOneSpillFileAcrossCrashesUntilItsFinalUnitOrTheNextAcquisition` [T P, unit, `SyncEngineSpillFileTests`, CR-W13-44: on a manual clock, three runs that each crash after parsing a spilled catch-up leave only `sync.json`, the run that applies it leaves the folder empty once its final unit committed, and a crash on the next spilled response leaves `sync.json` until the next acquisition empties the folder; it replaces the system crash loop `crashLoopOnLargeCatchUpKeepsOneSpillFile`, which killed the host 50 times, and the integration loop `spillDirectoryHoldsOneFilePerReaderAcrossFiftyEngineCrashes`, which crashed an engine over tuwunel 50 times on real backoffs (CR-W13-76)], `missingSpillFileRefetchesSnapshotAndSucceededRepairLeavesNoSpillFile` [T] |
| Storage: scratch read across owners | 6.9 `snapshotMissing`, backbone 2.1. | `repairInterruptedAfterAnyStateChunkResumesFromAFreshSnapshot` [an in-process `fail` at `repair.afterStateChunk` after chunk 0, 1, 4 or 9 of a snapshot ten times the chunk bound, the spill folder emptied as at acquisition, a second snapshot after a mass departure and a removed name: every member key, exactly the joined members, the absent name deleted, exact chunk counts, healthy, 2 `/state` requests, no spill file], `bootstrapChunkInterruptedByAcquisitionReRunsFromPending` [T] (attacks R3-INTEGRITY-06, R3-PERFORMANCE-03, R3-PERFORMANCE-07) |
| Work: terminal intents block successors | backbone 4.2 `intent_live_key`. | `failedIntentDoesNotBlockSuccessorWithSameKey` (engine level, FabricWork), `refusedSnapshotFailsTheRepairAndTheNextReportQueuesOneThatRestoresTheState` [T], `refusedReceiptLeavesItsFailedRowAndTheNextMarkReadIsSent` |
| Work: payload versions across builds | 5.6, backbone 4.2. | `unknownIntentPayloadVersionIsNeitherRunNorWritten`, `IntentFixtureTests`, BB-A30 |
| Storage: data jobs and the agent | 2.6, 5.5. | `notificationPathCorrectAtEveryMigrationChunk`, `agentRunsDataJobInChunksToItsEnd` (its footprint samples: the report `AgentBundleGuiReportTests/dataJobFootprintReport`, BB CR-W13-134) |
| Storage: checkpoints stall the writer | 2.1, 16. | `truncateCheckpointDefersWhileASecondConnectionReads` [a second connection holds the read mark; the checkpoint connection's `busy_timeout` is 0, CR-W13-46], `aCommitNeverCheckpointsTheLog`, `backgroundPassesKeepTheLogBoundedUnderSustainedWrites`, `durabilityPragmasMatchFileKind` (`wal_autocheckpoint=0` on every writer) |
| Storage: whole-room rebuilds | 4.1, 6.9, 10.1. | `repairInterruptedAfterAnyStateChunkResumesFromAFreshSnapshot` [chunks counted], `auditMismatchRepairsInChunks`, `snapshotChunkProjectionWorkIsEqualInARoomTenTimesLarger` [projection steps counted, not timed], `chunkedRelationsRebuildFromNothingEqualsWholeRoomRebuild`, `chunkedRelationsRebuildOfLargeRoomResumesInsidePhasesAndEqualsWholeRoomRebuild`, `chunkedSummaryRebuildOfDamagedNamesEqualsWholeRoomRebuild`, `chunkedRelationsRebuildWithAStrayReplacementRowEqualsWholeRoomRebuild`, `chunkedRelationsRebuildIgnoresAStaleReplacementRowOfAnotherRoom`, `applyIgnoresAStaleReplacementRowOfAnotherRoom`, `chunkedRelationsRebuildMovesEqualAggregatesStoredUnderAStaleHome`, `chunkedRelationsRebuildIgnoresAStaleAnnotationRowOfAnotherRoom`, `chunkedRelationsRebuildIgnoresAStaleThreadReplyRowOfAnotherRoom`, `applyIgnoresAStaleAnnotationRowOfAnotherRoom`, `applyIgnoresAStaleThreadReplyRowOfAnotherRoom`, `applyMovesEqualAggregatesStoredUnderAStaleHome`, `stateSnapshotThenTimelineLeavesTheAuditNoMismatch`, `stateBlockEventThenPaginatedPageEntersTheRelationsIndex`, `unnamedRoomMemberChangeProjectionWorkIsEqualInARoomTenTimesLarger` [projection steps counted], `memberNameReadsSeekTheirIndexes`, `relationsTailStatementsSeekTheirRoomIndexes`, `heroAndMemberCountReadsAreBoundedSeeks` |
| Receipts: counts and notifications disagree | 11.3. | `countsAndLedgerShareReadPosition` (property) |
| Storage: derived indexes not rebuildable | 4.1, 14.8. | `truncatedFtsAndDeletedSummariesRebuildInBackground` |
| Storage: in-process divergence | One writer actor; immutable pages. | `concurrentReadersAndWritersEqualSerialReplay` (TSan) |
| Sending: dependent operations on pending events | 12.2, 12.7. | `offlineSendEditReactRedactResolvesTargets` [T N P], BB-A31 |
| Sending: version skew between roles | 5.6, backbone 3.8, 4.2. | BB-A30 |
| Sending: duplicate messages | Persisted txn IDs, same bytes. | BB-A15 |
| Sending: failures hard to see | 12.3 phases, summary `send_queue`. | `tooLargeAndForbiddenShowDistinctReasonsAcrossRestart` [T P] |
| Sending: sent but not echoed | 12.6. | `echoInGapShownOnceAndMovesOnPagination` [T N P], `strippedTransactionIdNoDuplicates` [T P] |
| Sending: wrong retry per error class | Backbone 5.1, 4.6. | `sendErrorMatrixClassifiedAndTimed` [T P] |
| Sending: order violated | 12.2. | `firstOfFiveFailsThenSucceedsOrderPreserved` [T N P: without sync, its waits read terminal phases at the owner's commits and fail at once when the work goes idle; the user retries the item the store shows refused, and the order is the assertion], `photoThenTextOrder` [T N P] |
| Sending: slow echo | 12.8. | `echoWithin100msDuring300RoomCatchUp` [T N] |
| Sending: secondary processes | 12.9. | `agentQuickReplyThreadedAfterParentAndDecryptable` [T N V] (system) |
| Timeline: scroll jumps | Stable identities (7.2) for ES's anchors. | `windowIdentitiesStableAcrossInsertions` |
| Timeline: jump to event | Islands (7.5). | `permalinkOnAColdStoreIsAnIslandCentredByTuwunelsContextThatFoldsIntoMain` [T N] |
| Timeline: duplicates and identity | Unique slots, typed identities. | `viewModelIdentitiesUniqueUnderRandomBatches` (property) |
| Timeline: pagination loops | 7.4. | `hiddenEventsRoomOpensWithBoundedRequests` [T N] |
| Timeline: unbounded memory | Windows of at most 400 drawn rows and 10,000 stored rows (backbone 9.1). | `scrollingUpGrowsTheWindowToFourHundredRowsThenMovesIt` [unit, `TimelineModelWindowTests`: a window of messages never holds more than 400 rows and each scroll costs one read; a row count, never a footprint]; `aStretchLongerThanTheCapIsReadToTheCapAndSettles` [UI, `FoldedNewestStretchTests`: a stretch that draws nothing is read in about doubling steps up to the cap and no further] |
| Timeline: wrong termination | 7.3, 7.4. | `joinedVisibilityShowsBoundaryNotSpinner` [T N], `twentyEmptyPagesThenEventsShown` [P], `missingEndNoLoop` [P] |
| Timeline: stale results applied | 7.4 stale checks. | `heldPageIsDiscardedWhenItsGapClosedAndAppliedOtherwise` [T N P] |
| Timeline: stale timeline shown as current | `StreamFreshness`, `LiveEdgeState`. | `notificationOpenShowsCatchingUpUntilCommitted` [T N] |
| Timeline: lifecycle stalls | Per-room pagination priorities; repositories independent per room. | `roomSwitchNotBlockedByOtherRoomBackfill` [T N] |
| Timeline: timestamp ordering | Server order only. | `skewedTimestampsKeepArrivalOrder` [P] |
| Timeline: history around join | 9.1 seal and gap at join. | `acceptedInviteShowsSharedHistory` [T N] |
| Server: misclassified errors | 6.3 table, backbone 5.1. | `syncSurvivesHtml500Empty502Cloudflare520Html200Proxy404` [P] |
| Server: rate limits | Backbone; bulk operations as intents. | `bulkSpaceAdditionsHonourRetryAfter` [T P] |
| Server: federation lag, `/messages` pathologies | 7.4. | `emptyPagesRepeatingTheirTokenMakeGapUnavailableAndNeverRoomStart` [P] |
| Server: sliding sync defects | Not used. | n/a |
| Server: join-time inconsistency | Membership observation, prerequisites, early 403 retried. | `membersForbiddenTwiceThenDeliverAfterJoinObserved` [T N P] |
| Server: `/sync` quirks | 6.4 rules. | `leaveAndInviteSectionsResolveToInvite`, `duplicateEventOneItem`, `oldEventLiveNoNotification`, `sameNextBatchTenTimesBounded` [P] |
| Server: clock skew | 10.4 clamping; no wall clock. | `skewedClockAndYear2100TimestampDoNotReorder` |
| Server: duplicate data | Upserts by natural identity. | `duplicateEventsAndRoomsCommitOnce` [P] |
| Rooms: space graph | 9.6. | `grandchildThroughUnjoinedSubspaceAppears` [T N], `spaceCycleReadsEachSpaceEdgeOnce` (termination by counted edge reads, CR-W13-58), `spaceOrderIsTotal` (property), `invalidHierarchyTokenRestarts` [P] |
| Rooms: upgrades | 9.8. | `upgradeShowsOneEntryCarriesTagsAndRules` [T N], `tombstoneLoopKeepsSyncing` [P] |
| Rooms: join/leave/create before local | Observation and local application. | `aliasJoinNoDuplicateAndJoin504StillJoins` [T P], `killMidJoinResumes` [T] |
| Rooms: power levels | 9.7, 13. | `v12CapabilitiesMatchSpecTable` [T N], `powerLevelEditErasedByAStaleWriteKeepsBothAdminsLevels` [unit, `SharedDocumentRaceTests`, scripted server] |
| Rooms: `m.direct` | 9.5, 13. | `malformedDirectEntriesKeptAndMerged` [T N], `directGet500NoPut` [P] |
| Rooms: own membership inferred | 9.1. | `rejectionOnOtherDeviceRemovesInvite` [T N], `leave404DismissibleAcrossRestart` [P] |
| Rooms: history around transitions | 9.1, 7.4. | `acceptAfterTenMoreShowsAllForty` [T N] |
| Rooms: invites blank or spam | 9.2. | `invitedEncryptedRoomRendersNameAndInviter` [T N], `ignoredInviterHidden` [T N] |
| Rooms: DM start | 9.5. | `draftSurvivesBeforeCreateAndSecondOpenReusesRoom` [T N] |
| Rooms: bulk membership | 9.9. | `leaveSpaceThirtyRoomsUnderRateLimitKeepsDms` [T P] |
| Rooms: large-room members | 9.3. | `LoadMembersTests/membersAreWrittenInBoundedPartsAndCompleteOnlyWithTheLast` and the plan check of the member list's hot statements (`StatementPlanTests/hotStatementsNeverScanLargeTables`); the 200 ms is a report (17) |
| Rooms: server variance | 6.10. | membership tests tagged `.serverQuirks` (case `lazyEverywhere`; `StreamServerQuirkTests`) |
| Room list: latest event | 10.3. | `latestEventRules` (table) and the sync preview test |
| Room list: sort keys | 10.4, 10.5. | `activityOrderUnaffectedByTopicAndReaction` [T N], `sortKeyIsTotal` (property) |
| Room list: names and avatars | 10.2. | `nameFallbacksAliasHeroesEmptyWas` [T N] |
| Room list: performance | Incremental list order. | `SummarySegmentWorkTests/roomsOfASegmentCostWorkLinearInTheRooms` and `RoomListUpdateTests/viewModelUpdateUsesOneReaderTransaction` (counts; times are 17's reports) |
| Room list: filters and badges disagree | 10.6. | `filterRowsEqualIndependentSqlAndBadgesSumRows` |
| Room list: duplicated rows | Unique `sort_key`, identity snapshots. | `listSnapshotsHaveUniqueIdsUnderStress` |
| Room list: windowed lists | Complete local list. | `leaveRejoinWhileLoggedOutListedAfterLogin` [T N] |
| Room list: needs the network | 2.7. | `offlineLaunchRendersFullListAndSearch` [T P] |
| Room list: room status hidden | `send_queue`, `health`. | `failedSendBadgeVisibleInOtherSpace` [T P] |
| Relations: wrong timeline | 8.5. | `reactionAndEditToThreadReplyStayOutOfMain` [T N] |
| Relations: edits order-dependent | 8.3. | `editBeforeTargetAppliesAfterPagination` [T N], `redactedLatestEditReverts` [T N] |
| Relations: replies | 8.6. | `replyVariantsRenderQuotesOrPlaceholders` [T N] |
| Relations: nested encrypted events | Container room IDs; same decrypt path. | `bundledEditAndThreadReplyDecryptAfterLateKey` [T N V P] |
| Relations: reactions | 8.4. | `variationSelectorAndDelayedRedactionCounts` [T N P] |
| Relations: local echo of relations | Provisional rows. | `editWhileOriginalSendingNeverFlips` [T P] |
| Relations: bundles as authority | 8.9. | `bundledCountCannotResurrectRedactedReaction` [P] |
| Relations: request storms | 8.8. | `coldStartLoadsShareOneRequestPerIdAndARelaunchedLoaderAsksNothing` [T N P] |
| Search: room and people coverage | 14.6. | `offlineSwitcherFindsObscureRoomAndUnnamedDmMember` |
| Search: jump to result | 7.5, 14.9. | `encryptedResult5000BackOpensWithTrueNeighbours` [T N V] |
| Search: query parsing | 14.5. | `queryCorpusQuotesColonsOperatorsCjkCaseDiacritics` |
| Search: performance | 14.3, 14.5, 17. | `firstPageStepsAreEqualAtTenAndHundredThousandDocuments` [W: the same candidates and statement steps at 10,000 and 100,000 documents, account-wide and in a quiet room, warm and on fresh readers]; `SearchFirstPageReportTests` (report, 1,000,000 documents, warm and cold) |
| Search: result order | 14.3. | `searchFirstPageIsNewestByMessageTimeAfterBackfill` [T N: back-fill 2016 to 2024 newest page first, plus server-search islands and a re-paginated evicted range; the first page equals the brute-force oracle's 30 newest matches] |
| Search: edits, redactions | 14.4. | `alphaBetaGammaEditRedactSearch` [T N] |
| Search: UI races | Query sequence numbers. | `staleQuerySequenceDiscarded` |
| Search: mixed local and server | 14.1, 14.9. | `mergedLocalAndServerResultsLabelledAndDeduped` [T N P] |
| Startup: offline launch | 2.7, uncertainty enums. | `offlineLaunchServesCachedListTimelineSearch` [T P] |
| Startup: lazy "missing" read as "absent" | Coverage enums. | `hundredSendersNamesFetchedAndEncryptToAll` [T N] |
| Startup: new-device history | EI; DC: `decryption` marks update every projection. | `backupImportUpdatesPreviewsCountsSearch` [T N V] |
| Startup: stale shown as current | `StreamFreshness`. | as the timeline test |
| Startup: critical path contention | Sync lane first; bootstrap after skeleton; jobs lowest. | `delayedKeysQueryAndAccountDataDoNotDelayFirstListUpdate` [T P] |
| Startup: unexpected full syncs | Position atomic; reset only on server signal; targeted refresh on unignore. | `fiftyRestartsAlwaysCarrySince` [T P], `ignoreUnignoreNoPositionlessRequest` [T P] |

---
## 19. Spec coverage

### 19.1 OpenAPI files (`data/api/client-server`, 72 files, 166 operations)

Owner column: DC, or the subsystem that owns the file (backbone 10.1). For
DC's files the component is named; every DC operation is an `Endpoint` in
FabricAPI (ES) consumed through `RequestSender`.

| File | Operations | Owner | DC component and use |
|------|------------|-------|----------------------|
| `account-data.yaml` | set/get global, set/get per room | DC | Shared-document editor (13), markers (11.5); sync delivers the values. |
| `account_deactivation.yaml` | deactivate | EI | |
| `admin.yaml` | whois, suspend, lock | ES | |
| `administrative_contact.yaml` | 3PID management (8) | EI | |
| `appservice_ping.yaml` | ping | none | Application-service API, not a client concern. |
| `appservice_room_directory.yaml` | appservice directory visibility | none | Application-service API. |
| `authed-content-repo.yaml` | media download, thumbnail, preview, config | ES | DC reads `m.upload.size` through ES's cache (12.5). |
| `banning.yaml` | ban, unban | DC | `sync.membership` (12.1). |
| `capabilities.yaml` | capabilities | ES | DC consumes `m.room_versions` (`RoomVersionAdvice`, `RoomUpgradePlan` and Go to New Room's `SuccessorGate`, 9.8) and `m.forget_forced_upon_leave` (held-room commands). EI's `AccountManagementPolicy` (EI 1.34, CR-W5-12) consumes `m.set_displayname`, `m.set_avatar_url` and `m.profile_fields` (gating `edge.profileEdit` per field), `m.change_password` (`account.changePassword`), `m.3pid_changes` (adding and removing contacts in `account.administrativeContact`) and `m.account_moderation` (`edge.adminModeration`). |
| `content-repo.yaml` | upload, create, upload to mxc; deprecated v3 downloads | ES (DC calls create and upload) | Media steps (12.5) use `createContent` and `uploadContentToMXC`; so does ES's own profile photo (`edge.profilePhoto`, unencrypted, CR-W5-18); deprecated downloads unused. |
| `create_room.yaml` | createRoom | DC | `sync.createRoom`, `sync.openDM` (9.5). |
| `cross_signing.yaml` | device signing, signatures | EI | |
| `device_management.yaml` | devices (5) | EI | |
| `directory.yaml` | alias set/get/delete, local aliases | DC | `sync.roomAdmin`, alias joins (9.9). |
| `event_context.yaml` | context | DC | Islands (7.5). |
| `filter.yaml` | define, get | DC (implemented in FabricAPI, not called) | Filters are inline (6.2). |
| `inviting.yaml` | invite | DC | `sync.membership`. |
| `joining.yaml` | join by ID, join by ID or alias | DC | `sync.membership`; the servers go as `via` to a server advertising v1.12 or later and as `server_name` otherwise (12.1, CR-W14-43). |
| `key_backup.yaml` | backup (14) | EI | |
| `keys.yaml` | upload, query, claim, changes | EI | |
| `kicking.yaml` | kick | DC | `sync.membership`. |
| `knocking.yaml` | knock | DC | `sync.membership`, servers as for a join; stripped knock state (9.2). |
| `leaving.yaml` | leave, forget | DC | `sync.membership`; forget plus local deletion with consent (16). |
| `list_joined_rooms.yaml` | joined rooms | DC | Membership reconciliation after a skeleton (6.8). |
| `list_public_rooms.yaml` | directory visibility get/set, public rooms get/post | DC | Directory reads; visibility via `sync.roomAdmin`. |
| `login.yaml`, `login_token.yaml`, `logout.yaml`, `refresh.yaml`, `registration.yaml`, `registration_tokens.yaml`, `password_management.yaml`, `sso_login_redirect.yaml`, `oauth_server_metadata.yaml`, `whoami.yaml` | authentication and account | EI | |
| `message_pagination.yaml` | messages | DC | `PaginationController` (7.4), repair (6.9). |
| `mutual_rooms.yaml` | mutual rooms | DC | 9.9. |
| `notifications.yaml` | notifications list | PN | Not used for decisions (Law 17). |
| `old_sync.yaml` | events, initialSync, events/{id} (deprecated) | DC | Not used; superseded by sync, room event and context. |
| `openid.yaml` | request token | EI | |
| `peeking_events.yaml` | events (peek) | DC | Room previews of world-readable rooms, in memory (9.9). |
| `policy_server.yaml` | policy server well-known | none | `PolicyServerDiscovery.lookup` reads a server's key for Room Settings to show before it names the server; `m.room.policy` is otherwise parsed as state only (`RoomPolicyServer`, CR-W12-97). |
| `presence.yaml` | set, get | DC | `sync.presence` sets the choice and its status message (`status_msg`, CR-W6-17); the presence map from sync (1.2, 6.4) and the on-demand `GET /presence/{userId}/status` of `PresenceReads` (single-flight per user, merged into the map only when asked after its entry arrived, never written) read it (CR-W6-13). |
| `profile.yaml` | profile field set/get/delete, profile | DC (reads), ES (edits) | ES's `edge.profileEdit` sets and deletes fields and `edge.profilePhoto` sets `avatar_url` after its upload (ES 3.2, CR-W5-18); lookups for user IDs (14.6). |
| `pusher.yaml` | pushers get, set | ES | |
| `pushrules.yaml` | push rules (9) | DC (edits), PN (evaluation) | Per-rule shared-document edits (13.3); rules from sync account data. |
| `read_markers.yaml` | read markers | DC | `sync.publishMarker` (11.5). |
| `receipts.yaml` | receipt | DC | `sync.publishMarker`. |
| `redaction.yaml` | redact | DC | `sync.redact`. |
| `relations.yaml` | relations (3 forms) | DC | Thread fill (8.5, the `relType` form through `ThreadLoader`), relation fetch for aggregates (8; the two other forms are typed in FabricAPI and have no caller yet). |
| `report_content.yaml` | report room, event, user | DC | `sync.roomAdmin`. |
| `room_event_by_timestamp.yaml` | timestamp to event | DC | Jump to date (9.9). |
| `room_initial_sync.yaml` | room initialSync | DC | Previews of world-readable rooms (9.9). |
| `room_send.yaml` | send | DC | `sync.sendRoomEvent` transmit (12.4). |
| `room_state.yaml` | set state | DC | `sync.setState`, shared documents of state (13). |
| `room_summary.yaml` | room summary | DC | Previews before joining (9.9). |
| `room_upgrades.yaml` | upgrade | DC | `sync.roomAdmin`, settings migration (9.8). |
| `rooms.yaml` | event, state with key, state, members, joined members | DC | Fetch by ID (8.8), encryption state (12.4), repair (6.9), member fetch (9.3), test oracle (`joined_members`). |
| `search.yaml` | search | DC | Server search extension (14.9). |
| `space_hierarchy.yaml` | hierarchy | DC | 9.6. |
| `support.yaml` | support well-known | ES | `DirectoryReader.supportContacts` reads it anonymously from `https://<hostname of the user's server name>` (spec: "the hostname of the homeserver's server name"), not from the account's base URL. |
| `sync.yaml` | sync | DC | `SyncEngine` (6), bootstrap (6.5). |
| `tags.yaml` | tags get, set, delete | DC | Room tags shared document (13.3); tags from sync room account data. |
| `third_party_lookup.yaml` | protocols and lookups (6) | DC | Directory of bridged networks (9.9). |
| `third_party_membership.yaml` | invite by 3PID | DC | `sync.membership` (9.9). |
| `threads_list.yaml` | thread roots | DC | Thread list (8.5). |
| `to_device.yaml` | send to device | EI | |
| `typing.yaml` | typing | DC | `sync.typing`. |
| `users.yaml` | user directory search | DC | People search merge (14.6). |
| `versions.yaml`, `wellknown.yaml` | versions, client well-known | EI | |
| `voip.yaml` | TURN server | ES | |

### 19.2 Modules (`content/client-server-api/modules`)

| Module | Owner | DC component |
|--------|-------|--------------|
| `account_data.md` | DC | 6.4 step 4, 13 |
| `admin.md` | ES | |
| `content_repo.md` | ES | DC media send steps (12.5) |
| `device_management.md` | EI | |
| `dm.md` | DC | 9.5 |
| `end_to_end_encryption.md` | EI | DC: `RoomFactsSource`, encryption state (9.4), send integration (12.4), container room IDs (6.4) |
| `event_annotations.md` | DC | 8.4 |
| `event_context.md` | DC | 7.5 |
| `event_replacements.md` | DC | 8.2, 8.3, 12.7 |
| `guest_access.md` | DC (state, 9.10), EI (guest accounts, EI 1.36) | `m.room.guest_access` parsed and editable via `sync.setState`; a guest account's sync, joins by room ID, sends, state, invites, removals and bans through the state write, redaction through `PUT /send`, held markers and direct acceptances, thread gaps through `/messages`, a tombstone's successor (9.10) |
| `history_visibility.md` | DC | Boundaries (7.2), `RoomFactsSource.historyVisibility` for EI's key sharing |
| `ignore_users.md` | DC | 9.9 (hidden events, invites and previews; the list read for display), 10.3 (preview), 13.3 (Block and Unblock) |
| `image_packs.md` | DC (data), ES (UI) | `m.room.image_pack` state and `m.image_pack.rooms` account data parsed; both shared documents (13.3). `ImagePacks.available` offers the globally enabled packs, the room's own and those of its canonical spaces (the room's canonical `m.space.parent`, then that space's, while the user is joined, no room twice, at most 5), each pack named and pictured by its room where it states no name or avatar, and an absent or empty `usage` offers every usage; `ImagePackReferences` lists every `m.image_pack.rooms` reference, resolved or with its reason (room not in the store, not joined, pack absent, not loaded, invalid); `ImagePackEditor` checks a pack edit (shortcode grammar and uniqueness, the power to send the event, emoticons under 128 px warned) (CR-W12-81, CR-W12-82) |
| `index.md` | n/a | module index |
| `instant_messaging.md` | DC (data), ES (rendering) | Message types in FabricProtocol; name, topic, avatar, pinned events (13.3) |
| `invite_permission.md` | DC | 9.2, `M_INVITE_BLOCKED` interpreted as a typed failure of `sync.membership` |
| `mentions.md` | DC (outgoing `m.mentions`), PN (evaluation) | Outgoing content builder sets `m.mentions`; `PushContextSource` supplies own display name |
| `moderation_policies.md` | DC | `m.policy.rule.*` state parsed and shown; no automatic action |
| `mutual_rooms.md` | DC | 9.9 |
| `openid.md` | EI | |
| `policy_servers.md` | DC | `m.room.policy` parsed; server-side rejections surface as `rejected` sends |
| `presence.md` | DC | Presence map, `sync.presence` |
| `push.md` | PN | DC: push rules storage and edits, `PushContextSource`, counts (11.3) |
| `read_markers.md` | DC | 11.5 |
| `receipts.md` | DC | 11.1, 11.5 (threaded receipts) |
| `recent_emoji.md` | DC | 13.3 |
| `reference_relations.md` | DC | 8.10 |
| `report_content.md` | DC | 9.9 |
| `rich_replies.md` | DC (relations), ES (rendering) | 8.6; outgoing replies without fallbacks |
| `room_previews.md` | DC | 9.9 |
| `room_upgrades.md` | DC | 9.8 |
| `search.md` | DC | 14 |
| `secrets.md` | EI | |
| `send_to_device.md` | EI | |
| `server_acls.md` | DC | `m.room.server_acl` parsed; edited as shared document (13.3) |
| `server_notices.md` | DC | 9.9 |
| `spaces.md` | DC | 9.6 |
| `sso_login.md` | EI | |
| `stickers.md` | DC | `m.sticker` send and receive (12.1) |
| `tags.md` | DC | 10.5 sections, 13.3 |
| `third_party_invites.md` | DC | 9.9 |
| `third_party_networks.md` | DC | 9.9 |
| `threading.md` | DC | 8.5, 11.3 |
| `typing_notifications.md` | DC | typing map, `sync.typing` |
| `voip_events.md` | ES | Call events sent through `sync.sendRoomEvent` |

### 19.3 Core sections and room versions

| Spec section | DC component |
|--------------|--------------|
| Transaction identifiers (`_index.md` 304) | 12.4; one namespace per device shared by app and agent (backbone 4.5) |
| Filtering, lazy-loading (3086) | 6.2, 9.3 |
| Room event format, stripped state, size limits (3193-3315) | FabricProtocol envelopes; 65,536-byte send check (12.4); 1 MB stored-row cap (6.4) |
| Syncing (3345) | 6, 7.3 |
| Getting events, sending events (3469-3544) | 7.4, 8.8, 12 |
| Redactions (3544) | 8.7, `RoomVersionRules.redact` for v1-v12 |
| Forming relationships (3591) | 8 |
| Rooms: types, creation, aliases, permissions, membership, directory, summaries (3802-4175) | 9, 10 |
| User directory, profiles (4179-4236) | 14.6; edits are ES's `edge.profileEdit` |
| Room versions v1-v12 (`content/rooms/`) | `RoomVersionRules`: redaction algorithm, power-level value rules, creator privilege (v12), event ID format; differential test against tuwunel for each version (20.2) |

---

## 20. Test strategy

### 20.1 Levels

| Level | Target | DC content |
|-------|--------|------------|
| Unit | `FabricJSONTests`, `FabricSQLiteTests`, `FabricStoreTests`, `FabricWorkTests`, `FabricProtocolTests`, `FabricSyncTests`, `FabricSearchTests` | parsers, codecs, order keys, merge model, projection formulas, tokenizer, migrations with fixtures, statement plans |
| Integration | `FabricIntegrationTests/DataCore` | one `FabricRuntime` against `MemoryHomeserver` first; against a `ServerFarm` tenant of tuwunel behind the test's own proxy listener only where tuwunel's behaviour is the subject (docs/TESTING.md 2 "Servers", ES 1.13.1) |
| Interop | `FabricInteropTests/DataCore` | Fabric with nio peers (encrypted traffic through vodozemac) |
| System | `FabricSystemTests/DataCore` | app and agent hosts on one root: in process on `HostRig` over `MemoryHomeserver` first, as real `FabricHost` processes on `ProcessRig` only for what a process boundary shows (ES 1.13.8); crash points armed per member |
| Report | `FabricBench` DC scenarios and the `*ReportTests` suites | section 17's times, into the release report; never a gate (`scripts/test.sh report`, CR-W13-26) |

Every test body has exactly `// Arrange`, `// Act`, `// Assert` (lint L9);
names state scenario and outcome; assertions check returned data.

### 20.2 Counterparts per component

| Component | Counterpart | What it checks | Oracle strength |
|-----------|-------------|----------------|-----------------|
| Tape parser, `Decoded` | Python `json` (venv) over a fuzz corpus; spec canonical-JSON examples | Same values for valid documents; per-item isolation for poisoned ones | third-party implementation |
| `RoomVersionRules.redact` | tuwunel: redact events in rooms of versions 1-12 created by nio, compare Fabric's redacted form of the original with tuwunel's served redacted event | Byte-equal canonical JSON | third-party |
| `capabilities` (power levels) | tuwunel's authorization: nio attempts each action as users of each level; allowed or `M_FORBIDDEN` must equal Fabric's prediction | Per action and version | third-party |
| Sync engine, state model | tuwunel `GET /state` and `/joined_members` after every scenario | State hash and member set equality | third-party |
| Timeline order and gaps | tuwunel `/messages` full history (paginated to the start) and nio's send order | After filling all gaps, Fabric's `main` order equals the server's, every event once | third-party |
| Merge algorithm | Reference model (a list-of-lists simulator) in property tests | Order, uniqueness, closure rules over checked-in seed corpora (11 mixed, 10 island-heavy scenarios) asserted to reach every merge feature the opt-in 3,000-scenario `MergeSweepTool` sweep reaches (20.4) | weaker oracle (model written by Fabric's authors), labelled; complemented by the integration oracle above |
| Order keys | Property tests | Strict order, termination, length bound | weaker oracle, labelled |
| Send pipeline | nio receives and decrypts (vodozemac) | Exactly once, in queue order, identical txn IDs on retry (proxy log) | third-party |
| Shared documents | nio edits concurrently; tuwunel's final document | Every patch present, malformed entries preserved | third-party |
| Relations, threads | tuwunel `/relations`, `/threads`, bundles with `bundle_edit_relations = true` | Relation sets, thread membership, latest edit | third-party (bundles labelled as hints) |
| Room names | Test-script expectation per spec algorithm, cross-checked with tuwunel's sliding-sync `name` and `heroes` fetched by the harness (test use of MSC4186 only) | Display name per fixture room | spec plus third-party differential (weaker where the server's algorithm differs; differences listed) |
| Unread counts | Test-script ground truth (known sends, mentions, reads); tuwunel's `unread_notifications` for unencrypted rooms as a differential | Counts and certainty | ground truth plus third-party differential |
| Receipts | nio observes Fabric's receipts in its sync; Fabric observes nio's | Positions, thread IDs, monotonicity | third-party |
| Search | Test-script corpus (the plaintext nio sent) with brute-force substring matching | Result sets per query, the order of the first page (newest message time first), coverage counts | ground truth |
| Migrations | Fixture stores of every released schema; projection audit after migration | Content equivalence, budgets | weaker oracle (self), labelled |
| Projection audit | Rebuild versus incremental | Equality after every integration scenario (BB-A9) | weaker oracle (self), labelled; always combined with a third-party state oracle in the same scenario |
| Durability | Store probe of pragmas | `fullfsync`, `synchronous` on writer connections | weaker oracle (BB-A5) |

### 20.3 Fault injection

| Tool | Faults |
|------|--------|
| Fault proxy (`FabricTestHarness.FaultProxy`; one listener per test, every wait on the listener's virtual clock, ES 1.13.3) | delay (including delaying the first byte of a response by N virtual seconds), black-hole without RST, drop response after forwarding, replace status and body (HTML 5xx, 52x, 429 with and without `Retry-After`, 200 HTML), throttle to N KB/s, duplicate responses, rewrite JSON (flip `limited`, strip fields and `state_after`, inject malformed items, move rooms between sections, rewrite timestamps and counts), hold a response until a condition (a nio event stored), count concurrent requests per path and token (separating requests that carry `since`), record bytes; the faces of the `.serverQuirks` cases (`ServerFace`: `specMinimum`, `lazyEverywhere`, `hostile` (6.10) and `skewedAge`, applied to the test's own listener for Fabric's requests, never to a whole suite; `skewedAge` shifts `unsigned.age`, `origin_server_ts` and optionally the `Date` header per event, the way federation skew appears on tuwunel, backbone F21); the server's timers on the listener's clock: virtual `/sync` long polls, token expiry, `unsigned.age` and `Date`, a rate-limit bucket (ES 1.13.3, CR-W13-66) |
| Crash points (`CrashPoint`, debug builds) | Named: `sync.afterParse`, `sync.afterNormalize`, `sync.inRoom(k)`, `sync.afterSegment(k)`, `sync.afterStatePart(k)`, `sync.beforeProjections`, `sync.beforeCommit`, `sync.afterCommitBeforePublish`, `intent.afterLocalCommit`, `intent.afterRequestBeforeRecord`, `import.afterImportBeforeInboxDelete`, `job.inChunk`, `migration.inStep(k)`, `bootstrap.inChunk(k)`, `repair.afterStateChunk` (after an `applyState` chunk's writes, inside its transaction; no index, since the chunk ordinal is not persisted: a world's `k+1`-th reach is chunk `k`, CR-W13-55), `search.inIndexChunk`. Generic commit boundaries (`CommitBoundary`, FabricStore), each carrying the database file it writes: `store.beforeCommit` and `store.afterCommit` around the `COMMIT` of `FencedWriter.write` (after it, before the change feed publishes, so a `fail` there leaves the commit in the file unpublished); `shared.<kind>.beforeCommit` and `shared.<kind>.afterCommit` around every `SharedDatabase` transaction, the schema steps of opening included (`<kind>` is `inbox`, `registry`, `agentStatus`, `uiState` or `accountStore`); `lease.afterBump` after `FileLeaseAcquirer`'s generation bump commits, before the lease is handed back. Arming: a test arms its own tasks only, through `CrashPoints.withRules` (a task-local `CrashScope`, inherited by child and unstructured tasks; `CrashPoints.bound` carries it onto a thread of its own, as the acquirer's lock thread does). The scope owns a world, the root folder of the stores it simulates; it counts every reach by name, so a boundary without an index has a world ordinal (`CrashScopeMatch.occurrence(k)`, listed as `name#k`), and its actions are `fail`, `halt` (the world dies: its handler runs once and every later point of the world fails), `observe` (the reaching thread runs the rule's observer with the boundary at that instant, outside the scope's lock, and proceeds, and the world lives on; a crash matrix uses it to image the root at a boundary without a kill, CR-W13-65) and `pause` (the reaching thread parks until released). A world can be abandoned (`CrashScope.abandon()`, `CrashWorldLife.abandoned`: an in-process rig member that died): every later point fails, a reach parked at a pause fails once let go, the lock files its tasks hold (`LockDescriptor` and `HeldRoleLock` record themselves through `CrashScope.hold(_:)`) are released at that instant, and `LockFile.lock` and the role locks give back any lock a task of an abandoned world takes later (`ENOLCK`) (CR-W13-104). A reach of a generic boundary outside every scope whose file lies under a live world's root is recorded as a fault of that world (`CrashScope.faults`, one per file), never a trap; a file under no live root is ignored, so parallel tests never touch each other. Named points carry no file and get no such check. Process-wide arming (`CrashPoints.arm`, `FABRIC_CRASH_POINTS` with `fail`, `terminate` and `trap`) stays for spawned hosts and test copies; `trap` stops the process with the trap instruction in `CrashPoints.trap(at:)` (`fabric_crash_file_trap`), as a Swift runtime trap does, a real crash that a test copy's crash file reports by that frame (backbone 1.6.1; the acceptance runner's `--plant-crash`); `halt`, `observe` and `pause` never parse from the environment. Release builds return a constant `.proceed` without reading any arming (CR-W13-20). A `halt` kills a crash world (`CrashWorld`, FabricTestStore, CR-W13-32): one simulated process per incarnation over a root; at the kill the root is cloned under the test VFS world lock without `-shm` and `.lock` files, every later SQLite call and every call of the dead incarnation to a double that outlives it (`MemoryKeychain`; `CrashWorld.current`) is dropped, its tasks are cancelled and awaited, and the clone replaces the root for the successor. `CrashMatrix` kills an operation at every boundary its two identical dry runs list, once and again in recovery, and judges each recovered state; a declared named point missing from the list, a missed kill or an out-of-scope fault fails it. Keychain item lanes carry the caller's scope onto their threads |
| Disk | A store's disk full is the test VFS's `full`/`fullUntilReleased` fault at an I/O ordinal (next row); one real 16 MB APFS image (`hdiutil`), filled to its last block, checks once that a real full volume ends as the fault does (`DiskFullParityTests`, CR-W13-74). The media cache writes plain files outside SQLite, which the test VFS cannot fault, so its full disk is a real 64 MB APFS image filled to its last block (`MediaIntegrationTests/mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact`, C79) |
| SQLite I/O (test VFS, ES 1.13.5, CR-W13-31) | Every test process's connections run on `SQLiteTestVFS`, which never flushes and records each world's writes, truncates, syncs (role, `FULL` or `NORMAL`) and deletes by I/O ordinal in a sync ledger. Faults by ordinal: `kill` (the world's root is cloned at that instant under the world's lock and every later call is dropped), `full`, `fullUntilReleased` (`SQLITE_FULL` until released) and `ioError` (`SQLITE_IOERR_WRITE`, `_TRUNCATE`, `_FSYNC`, `_DELETE`). Power loss: an image of the root with every unsynced write lost, a seeded subset lost or one write torn inside a 512-byte sector. Trust boundary: that `F_FULLFSYNC` reaches the medium and APFS orders its metadata is Apple's and SQLite's promise; Fabric proves that it issues the syncs and orders its files. `observe` and `snapshot` image an instant without killing the world; `PowerCutMatrix` (FabricTestStore, CR-W13-44) runs an operation once to list its calls and once more imaging every durable instant (before and after each sync, truncate and delete, between steps, after the last call) under the models the matrix picks for each cut, and judges a successor's reading of each image. Per store kind (`PowerLossMatrixTests`) and across the inbox import and delete (`InboxPowerLossTests`) every cut is imaged with every unsynced write lost, a seeded subset lost and one write torn. Across the creation journal (`CreationPowerLossTests`) every cut is imaged with every unsynced write lost only: the journal's question is which commits of which file a cut keeps, every commit of the registry and the store syncs before it returns, so a write of the commit in flight that landed anyway gives the image of the next cut, and torn or partly landed writes within one file are the per-kind matrix's |
| Store damage | Byte flips in the closed database file (FTS shadow pages, a `room_state` page), deleted rows through a test-only writer (`FabricTestDoubles`), schema version set above the build |
| Clock | `TestTimeSource` for deadlines and backoff; no DC behaviour reads the wall clock. Every DC transaction's `CommitContext.now` and every retry instant of the fetch paths is the process's `TimeSource.continuousNow` (the sync engine's parts, `PageExchange`, `EventLoader`, `ContextLoader`, `ThreadLoader`, `SpaceHierarchyCache`), and receipts come from the coordinator's process clock, so a test or host clock drives windows and recency (backbone 3.7, CR-W6-4) |
| Processes | In process first: `HostRig` members (ES 1.13.8) are paused at crash points, abandoned (a simulated kill: every later point fails and their locks are released at that instant, CR-W13-104) and handed over at enumerated steps on the rig's manual clocks, never at random instants. `ProcessRig` runs real `FabricHost` processes only for kernel locks, lifecycle signals (SIGSTOP, SIGCONT, SIGTERM), cross-process visibility and the launch environment. SIGKILL appears only in one real-kill parity test per store kind (lint L25, docs/TESTING.md rule 5): `RealKillParityTests` for the inbox, `registry.sqlite` and `agent.sqlite` (ES 1.13.5, CR-W13-46: a child killed with `SIGKILL` at a boundary and a crash world halted there leave equal logical digests); the account store's is `RealKillPerStoreSystemTests/accountStoreKilledBetweenSegmentsHandsOverWithTheNextGeneration` (BB-A2, CR-W13-120): a host killed between two segments of its first response leaves, room by room, exactly the committed segments' rows a halt there leaves |

### 20.4 Property and model tests

`mergeMatchesReferenceModel` (with the invariant `syncBatchEventsAlwaysLandInMain`: after any `liveEnd` merge every event of the batch is in `main`, and no two gaps are adjacent), `orderKeyBetweenIsStrictAndBounded`,
`repairNeverMergesTimelineAtLiveEnd`, `receiptForUnplacedEventResolvesAtPlacement` (random interleavings of receipts and placements: `resolved_key` equals the greatest placed key any receipt named), `sortKeyIsTotal`, `spaceOrderIsTotal`, `incrementalProjectionEqualsRebuild`
(random batches into an in-memory store), `sharedDocumentPatchPreservesUnknown`,
`tokenizerMatchesSubstringSemantics` (random Unicode text: a query that is a
substring after folding is always found; candidates that are not substrings
are always filtered), `unreadCountsEqualBruteForce`.

The merge, order-key, sort-key and space-order properties run bounded, deterministic domains chosen so that the run
proves what a large random sample only made likely (docs/TESTING.md rule 4, CR-W13-58); the others above keep the
domains their own descriptions give (random interleavings, batches and text are seeded samples). The merge
properties run checked-in seed corpora; every merge they make records a `MergeFeature` (the kind of merge, such as a
sync with a rewritten `limited` flag, an overlapping backward page, a `/context` racing a sync or a later page of
the final fill, crossed with what its `MergeReport` shows: inserted, folded from an island, placed in an island, gap
created, folded, closed or coalesced, boundary placed, live end continued or broken, nothing placed), and each test
asserts that its corpus reaches exactly the features the full 3,000-scenario sweep reaches, so a corpus that stops
reaching a path fails. The sweep is `MergeSweepTool`, run only on request (`FABRIC_MERGE_SWEEP=1`): it fails naming
any failing seed, which then joins its corpus, and prints a greedy covering corpus. Order keys are checked for each
key of a catalogue of boundary keys (smallest and largest majors, adjacent majors, fractions of one to eight bytes)
against the next two keys in key order and against open sides, and the one-spot length bound by the exact bounds the
100,000th insertion at one spot sees; sort keys and space child orders over the products of their fields' boundary
values.

### 20.5 Static checks

`StatementPlanTests` (2.2, lint L11) and `oneImplementationPerConcern`: a
symbol-graph check that `RoomNaming.displayName`, `TimelineMerge.apply`,
`LatestEvent.select`, `UnreadRules.counts` and `SearchTokenizer.tokens` each
have exactly one definition and that the room list, header, notification
body builder (PN) and search call them rather than local copies.

---

## 21. Interfaces with other subsystems

### 21.1 Provided by DC

| Interface | Consumers | Notes |
|-----------|-----------|-------|
| Backbone store and work contracts (`FencedWriter`, `ReaderPool`, `ChangeFeed`, `IntentEngine`, ...) | all | backbone 10.2 |
| `RoomFactsSource` | EI | members with completeness (9.3), `RoomEncryption` (9.4), history visibility, own membership, room version |
| `RoomFacts.historySharing` | ES (details panel, `RoomHistorySharingModel`) | whether the room's encrypted messages may be shared with new members (`HistorySharingDisplay`), EI's `HistorySharingRule` over the room's sticky encryption (9.4) and its history visibility, read in one transaction, so it follows a synced change in the commit that carries it (EI 1.30, A82) |
| `PushContextSource` | PN | room version, power levels, member count, own display name, sender display name, decrypted content access by event |
| `LedgerReadModel` | PN (ledger projection, crossRoom stage) | per transaction: `placedInMain` (events first placed in a room's main sequence, any writer, islands spliced at the live end included, with order keys and clamped ages, as PN's `PlacedEvent`; for each own `m.room.member` event with membership `join`, `PlacedEvent.ownJoin` carries DC's `OwnJoinKind`: `transition` when the previous own membership was not `join`, from `unsigned.prev_content` or the stored previous own member event, `profileChange`, or `unclassified`, 9.1), own membership transitions, including ones applied locally from intent outcomes (9.1), gaps placed with their keys (quarantine gaps included, and the gap recorded at the live end when own membership enters `joined` with a limited timeline, also in a room whose main sequence is empty, 9.1), gaps deleted by coalescing as (surviving ID, deleted ID), the survivor always being a gap that already existed and keeps its ID (7.3), whether the transaction advances the sync position, rooms seen for the first time and the skeleton kind; for a sync segment, `CommitOrigin.syncBatch` exposes the request's `SyncPositionDigest` (backbone 2.3) and whether the segment is final (PN's episode key, PN 1.7.5); per event: thread assignment, effective content version, redaction state, sender label as `Knowledge<SenderLabel>` (`.unknown(.partialData)` while a sender lookup is pending, 9.3); per scope: `ReadPosition.effective`; per room: summary name, DM flag, invite data |
| `TimelineRepository`, `RoomListRepository`, `MemberRepository`, `OutgoingRepository`, `SearchRepository`, `SpaceRepository`, `InviteRepository` | ES (presentation), PN (notification bodies and deep links) | immutable pages with `StoreVersion` |
| `ReadPosition`, `UnreadRules`, `RoomNaming`, `LatestEvent`, `Arrival` (diagnostic) | PN, ES | single implementations |
| `VerificationRoomSends` (EI's `VerificationRoomTransport`), `InRoomVerificationIngest` (the batch's hand-over to `VerificationService.receiveInRoom`) and `VerificationLaneFailures` (a verification send's definitive failure handed to `VerificationService.report(.sendFailed)` or `recordUnsentInRoomRequest`); `SendContext.verification` and `SyncEngineParts.verification` carry EI's `VerificationService` | EI | 6.4 step 5g, 12.1; EI 1.24 |
| `OutgoingMediaReader` implementation | ES FabricMedia | staged ciphertext of sent media: `stagedFile(for:)` returns `Knowledge<StagedCiphertext>`, `markImported(_:)` (12.5, 16, ES 5.1) |
| Command kinds of backbone 10.4 (DC row) | ES, PN | typed payloads |

### 21.2 Needed from EI

```swift
/// Crypto work inside DC's batch transaction (declared in FabricE2EE; EI 1.16 is the canonical declaration, repeated
/// here for the calls DC makes, backbone 10.2).
package struct CryptoIngest: Sendable {
    /// Built by the account runtime with `DecryptionSources`: DC's `EncryptedEventSource` and
    /// `EventMembershipSource` (`RoomFactsSource.membershipAt`), PN's `NotificationRelevance`, the key backup's state.
    package init(device: OwnDevice, creator: IntentCreator, sources: DecryptionSources,
                 consumers: [any ToDeviceConsumer] = [])
    /// `preDecrypt` in the prepare stage, `eventRedacted` in the redaction step (8.7), `eventsEvicted` in the
    /// eviction chunk (16).
    package let decryption: DecryptionService
    /// To-device events in server order (backbone 2.2 step 2).
    package func applyToDevice(_ events: [Decoded<ToDeviceEvent>], context: IngestContext,
                               in txn: inout WriteTransaction) throws(StoreFailure) -> ToDeviceSummary
    /// Device lists, key counts, fallback keys (step 3).
    package func applyKeyMetadata(_ metadata: KeyMetadata, context: IngestContext,
                                  in txn: inout WriteTransaction) throws(StoreFailure)
    /// Membership changes that affect tracking and rotation (step 5g); once per state part of an oversized room,
    /// with that part's member events only (6.4 step 5a, EI 1.14).
    package func applyMembershipChanges(_ changes: MembershipChanges, room: RoomId,
                                        in txn: inout WriteTransaction) throws(StoreFailure)
    /// Decrypts a room's stored encrypted events, using prepared results when still valid (step 5g).
    package func decryptRoomEvents(_ events: [EncryptedEventRef], room: RoomId, prepared: PreparedDecryptions,
                                   in txn: inout WriteTransaction) throws(StoreFailure) -> RoomDecryptionSummary
    /// Continuity was lost: every tracked device list becomes dirty, in the continuity-loss transaction (6.8).
    package func continuityLost(in txn: inout WriteTransaction) throws(StoreFailure)
}

/// Read access to decrypted payloads for rendering, previews, search and push context (any process).
package protocol DecryptedPayloadReader: Sendable {
    /// The decryption state and, when decrypted, the sealed payload's plaintext JSON view.
    func payload(for event: StoredEventRef, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> DecryptionState
    /// The same inside a write transaction, for projections (summary preview, counts, inline search indexing).
    func payload(for event: StoredEventRef, in txn: borrowing WriteTransaction) throws(StoreFailure) -> DecryptionState
}

/// The single encryption decision and the two encryption steps of a send (backbone 10.2, EI 1.17).
package protocol EncryptionService: Sendable {
    /// The decision from DC's sticky tri-state.
    func decide(room: RoomId, eventType: EventType,
                in txn: borrowing ReadTransaction) throws(StoreFailure) -> EncryptionDecision
    /// Ensures a valid outbound session (rotating it when a trigger holds) and creates the key-share
    /// work; `ready` carries the session reference the send must encrypt with and its dependencies.
    func prepareShares(room: RoomId, purpose: SendPurpose, send: IntentID,
                       in txn: inout WriteTransaction) throws(StoreFailure) -> SharePreparation
    /// Megolm-encrypts with exactly the prepared session; never rotates or creates a session.
    /// Throws `sessionReplaced` when the room's row no longer holds `prepared` or it is marked retiring.
    func encrypt(_ content: OutgoingContent, room: RoomId, prepared: OutboundSessionRef,
                 in txn: inout WriteTransaction) throws(EncryptFailure) -> EncryptedContent
}
```

Also from EI: `DecryptionService.preDecrypt` (backbone), `SealingKeyProvider`
with `derivedKey(.searchIndex)` (14.3), the `CommitObserver` registration and
`StoreIdentityVerdict` (15), `CustodyMirror.ensure(atLeast:)` and the custody
watermark committed with every outbound crypto output (12.2, EI 1.7),
`AttachmentDecryptor` streaming decryption in FabricCrypto for
`decryptForUpload` (12.5; staging encryption with `AttachmentCipher` is ES's,
EI 1.29), the typed patch outcomes of 13.2 consumed by EI's kinds, and the rule that every late decryption marks `decryption`
at `.event(room, event)` scopes so DC's projections update (backbone 2.3).
DC requires EI's undecryptable reasons to be readable per event for
`PreviewState.undecryptable` and search coverage. DC also requires: inline
re-decryption capped at 200 events per transaction across all keys it imports
(backbone 2.3), and a replay guard (`megolm_index_use`) that does not reference
`event_nid` and whose residue under eviction is bounded (16).

### 21.3 Needed from PN

`PushEvaluator` and `PushEvaluationContext` (FabricPush) for counts (11.3);
the ledger projection registered in the crossRoom stage reading
`LedgerReadModel`; `AttentionFacts`, `SyncBatchKind` and `PaginationPurpose` in `CommitContext` and `CommitOrigin`
(backbone); the supervisor for `SyncEngine` and jobs; the startup state
machine calling DC's steps of 2.7; `OwnershipCoordinator` calling
`LeaseAcquirer`; `ProcessSignals`; registration of DC's deferred jobs with
their `DrainPolicy` in `AccountRuntime`; routing of notification actions
(mark read, quick reply) as DC commands; `GapFillWorkSource` (7.4) over
`notify_gap_work`, looked up by the gap-fill intent's own ID (an index on
`intent_id`), with a work row re-pointed to the surviving gap and keeping its
own `intent_id` when coalescing deletes its gap, and deleted when its gap is
closed or becomes `unavailable` (PN 1.7.7); the count of agent process deaths at
one sync position without a committed final segment in `agent.sqlite` and its
`catchUpKeepsFailing` problem (backbone 6.4, PN 1.10.2).

### 21.4 Needed from ES

| Need | Detail |
|------|--------|
| Endpoints | FabricAPI `Endpoint`s for every DC operation of 19.1, including `use_state_after`, inline `filter`, `/messages` `to`, `/relations` `from`/`to` with sync tokens. |
| Request lanes and classes | `sync` (one request at a time; `TimeoutProfile.longPoll` for `timeout > 0`, `.computed(attempt:)` for `timeout = 0` and skeletons, idle 60 s after the first byte, unbounded total while bytes flow, received bytes reported per request trace), `pagination` (per-room single flight is DC's; class concurrency 4), `send` (room events), `fetch` (by ID, hierarchy, profiles), `maintenance` (bootstrap chunks, back-fill, server search). |
| Transfers | `TransferSender` uploads with known length, progress callbacks, inactivity timeouts, resumable retries to the same `mxc`. |
| Capabilities | Cached `m.upload.size`, `m.room_versions`, profile capabilities as `Knowledge` (backbone 5.5). |
| Rich text | FabricRichText plain-text projection, reply-fallback stripping, mention extraction, Markdown to HTML for outgoing content. |
| Media staging | App-side preparation of `MediaPlan` before submitting a media send: the file and thumbnail staged only as `StagedCiphertext` under random names (12.5, ES 1.5.7). |
| Attention | Presentation decides when the user has seen events and submits `markRead`/`setFullyRead` (11.5). |
| Call state | ES's `CallState` projection reads DC's timeline rows and declares DC's input kinds. |
| Guest requests | The coordinator's guest rule (ES 1.3.7): a guest token goes only with the module's operations, optional-token reads go without it, and anything else ends `rejected(M_GUEST_ACCESS_FORBIDDEN)` before sending, so a DC step a guest profile should never reach fails typed instead of reaching the server (9.10). |

---

## 22. Backbone issues

Each request was decided in the integration revision:

| # | Request | Decision |
|---|---------|----------|
| 22.1 | `atLeast(n, UnreadUncertainty)` | Accepted (backbone 5.5). |
| 22.2 | Projection inputs: `relations` for counts, `outgoing` for relations, `membership` for list order | Accepted (backbone 2.3), with `receipts` narrowed to own receipts and the new `othersReceipts` that no projection reads (attack R1-P5). |
| 22.3 | `SearchIndex` with inline indexing under a cap | Accepted (backbone 2.3). |
| 22.4 | `ParkReason.documentNeedsAttention` | Accepted (backbone 4.3). |
| 22.5 | `StoreLifecycle.awaitingFirstSync` | Accepted (backbone 3.2, 3.8). Readers may read a store in `awaitingFirstSync`, so the room list renders skeleton segments as they commit (6.5, attack R2-PERFORMANCE-09). |
| 22.6 | Definition of an acknowledging request; BB-A6 counts requests with `since` | Accepted (backbone 2.6, BB-A6). |
| 22.7 | `.job` origins never notify; the ledger keys on `Arrival` | Rejected: that rule let any non-notifying writer consume an event's notification (attacks R1-IC-01, R1-B1). Eligibility is first placement after the room's horizon for every origin (PN 1.7.3); `Arrival` is diagnostic (7.6). |
| 22.8 | `ReaderPool` gets the sealing provider | Accepted (backbone 10.2: readers unseal through the codec). |
| 22.9 | `LedgerReadModel` | Accepted (backbone 10.2), extended with `placedInMain` and `ReadPosition`. |
| 22.10 | Placeholder values in composite primary keys | Accepted under the stated conditions (`CHECK`-pinned, never exposed). |
| 22.11 | Round two: oversized rooms in state parts, the two-pass reader, fixed spill names, no per-response ledger state, per-transaction inline re-decryption cap, crash-safe `checkpoint_fullfsync = 1` with `CorruptionPolicy`, quarantine as a gap with keyed `quarantine_item`, the inbox that never refuses an old writer, unknown kinds left in the inbox, `LocalStepKind.freezesRequest`, `StorageHealth.overBudget` | Applied to the backbone in the same revision (backbone 2.1 to 2.4, 2.7, 3.2, 3.8, 4.2 to 4.4, 5.2, 5.5); decisions in `attacks/round2/RESOLUTION-data-core.md`. |
| 22.12 | Round three: canonical role dispatch with `LaunchRole` in FabricCore (backbone 1.4.1), spill files as refetchable scratch emptied by `LeaseAcquirer`, the yield that cancels a request without a byte, `intent_live_key` and intent `payload_version`, readiness waits that are not parks, the skeleton's episode digest from the continuity epoch, the quarantine residue savepoint and `next_batch` gap token, state parts bounded by bytes with per-part membership changes, `GapFillWorkSource`, reported budget rows | Applied to the backbone in the same revision (backbone 1.1 to 1.4.1, 2.1 to 2.3, 2.7, 3.1 to 3.3, 4.2, 4.4, 4.5, 6.4, 9.1, 10.2, 11); decisions in `attacks/round3/RESOLUTION-data-core.md`. |
